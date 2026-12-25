#if DEBUG
  import AppKit
  import FuretCore

  /// Debug builds only: with `FURET_CONTROL=<socket>`, `scripts/furet` drives the running app and
  /// reads its state, one command per connection. For agents checking their changes in the app.
  nonisolated final class ControlServer: @unchecked Sendable {
    typealias Handler = @Sendable (String) async -> String

    private let socket: Int32
    private let path: String
    private let source: DispatchSourceRead

    init?(path: String, handler: @escaping Handler) {
      unlink(path)
      let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      guard fd >= 0, path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
      withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
      let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
      }
      guard bound == 0, listen(fd, 8) == 0 else {
        close(fd)
        return nil
      }
      socket = fd
      self.path = path
      source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "app.furet.control"))
      source.setEventHandler {
        let client = accept(fd, nil, nil)
        guard client >= 0 else { return }
        Task.detached {
          let reply = await handler(Self.readLine(client))
          Self.write(reply.hasSuffix("\n") ? reply : reply + "\n", to: client)
          close(client)
        }
      }
      source.resume()
    }

    deinit {
      source.cancel()
      close(socket)
      unlink(path)
    }

    private static func readLine(_ fd: Int32) -> String {
      var data = Data()
      var byte: UInt8 = 0
      while data.count < 65_536, read(fd, &byte, 1) == 1, byte != UInt8(ascii: "\n") { data.append(byte) }
      return String(decoding: data, as: UTF8.self)
    }

    private static func write(_ text: String, to fd: Int32) {
      let bytes = Array(text.utf8)
      var sent = 0
      while sent < bytes.count {
        let count = bytes[sent...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count > 0 else { return }
        sent += count
      }
    }
  }

  struct ControlError: Error, CustomStringConvertible {
    let description: String
  }

  extension AppController {
    static let controlHelp = """
      state                  windows, tabs, Go to Folder and sheets, as JSON
      rows [count]           names in the current tab (default 50), "*" before selected ones,
                             indented in expanded folders, which end with "/", then their tags' colors
      go <path>              opens a folder in the current tab
      sidebar <title>        picks a sidebar entry, like a click: a place, a disk or a tag
      select [name]          selects a row by name, or nothing
      menu <title|action>    runs a menu item, by its title or its action ("newWindowForTab:"); a color
                             of File > Tags toggles that tag on the selection
      press <name>           clicks the first button of the front window (or its sheet) whose identifier, accessibility
                             label or title is <name> ("Eject “Disk”"), like a click
      pick <item>            chooses <item> in the front window's pop-up button that has it
      key <combo>            sends a key: cmd+t, cmd+shift+g, down, return, escape, tab, space, delete
      type <text>            types text where the focus is
      wait [seconds]         until reloads and searches settle (default 5)
      size <width> <height>  resizes the current window, its top left corner kept
      appearance <mode>      light, dark or system: the app's appearance, whatever the Mac's
      region                 where the current window and its panels are on screen: x,y,width,height
      snapshot <png>         (scripts/furet) captures that region
      render <png> [title]   draws the frontmost window, or the one whose title contains [title] (Get Info...),
                             into a PNG from the app: works with the screen
                             locked or asleep, but blurs and vibrancy may draw plainer than on screen
      quit
      """

    func startControl() {
      guard let path = options.control else { return }
      control = ControlServer(path: path) { [weak self] line in
        await self?.control(line) ?? "error: the app is gone"
      }
      if control == nil { log.error("cannot listen on \(path, privacy: .public)") }
    }

    func control(_ line: String) async -> String {
      let line = line.trimmingCharacters(in: .whitespaces)
      let (command, argument) =
        line.firstIndex(of: " ").map { (String(line[..<$0]), String(line[line.index(after: $0)...])) } ?? (line, "")
      do {
        return try await run(command, argument.trimmingCharacters(in: .whitespaces))
      } catch {
        return "error: \(error)"
      }
    }

    private func run(_ command: String, _ argument: String) async throws -> String {
      switch command {
      case "", "help":
        return Self.controlHelp
      case "state":
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(controlState()), as: UTF8.self)
      case "rows":
        let browser = try currentTab().browser
        let count = min(Int(argument) ?? 50, browser.table.numberOfRows)
        let selected = browser.table.selectedRowIndexes
        return (0..<count).compactMap { index in
          browser.row(index).map { row in
            let indent = String(repeating: "  ", count: Int(row.depth))
            let size = row.kind == .dir && browser.sizes != nil ? "  " + browser.sizeText(row) : ""
            let tags =
              row.tagColors.isEmpty ? "" : "  tags " + row.tagColors.map { Tags.name($0) }.joined(separator: ", ")
            return (selected.contains(index) ? "* " : "  ") + indent + row.name + (row.expanded ? "/" : "") + size
              + tags
          }
        }.joined(separator: "\n")
      case "go":
        let browser = try currentTab().browser
        await browser.navigate(to: (argument as NSString).expandingTildeInPath)
        return browser.history.current ?? ""
      case "sidebar":
        let sidebar = try currentTab().sidebar
        let item = sidebar.sections.lazy.flatMap(\.children).first { $0.title == argument }
        guard let item, case let row = sidebar.outline.row(forItem: item), row >= 0 else {
          throw ControlError(description: "no sidebar entry named \(argument)")
        }
        sidebar.outline.selectRowIndexes([row], byExtendingSelection: false)
        return "ok"
      case "select":
        let browser = try currentTab().browser
        guard !argument.isEmpty else {
          browser.table.deselectAll(nil)
          return "ok"
        }
        let index = (0..<browser.table.numberOfRows).first { browser.row($0)?.name == argument }
        guard let index else { throw ControlError(description: "no row named \(argument)") }
        browser.table.selectRowIndexes([index], byExtendingSelection: false)
        browser.table.scrollRowToVisible(index)
        browser.view.window?.makeFirstResponder(browser.table)
        return "ok"
      case "menu":
        return try performMenuItem(argument)
      case "press":
        return try press(argument)
      case "pick":
        return try pick(argument)
      case "key":
        try sendKey(argument)
        return "ok"
      case "type":
        for character in argument { try sendKey(String(character), literal: true) }
        return "ok"
      case "wait":
        await settle(timeout: .seconds(Double(argument) ?? 5))
        return "ok"
      case "size":
        let numbers = argument.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2, let window = try currentTab().window else {
          throw ControlError(description: "size needs a width and a height")
        }
        var frame = window.frame
        frame.origin.y += frame.height - numbers[1]
        frame.size = NSSize(width: numbers[0], height: numbers[1])
        window.setFrame(frame, display: true)
        return "ok"
      case "appearance":
        let names: [String: NSAppearance.Name?] = ["light": .aqua, "dark": .darkAqua, "system": nil]
        guard let name = names[argument] else {
          throw ControlError(description: "appearance is light, dark or system")
        }
        NSApp.appearance = name.flatMap(NSAppearance.init(named:))
        return "ok"
      case "region":
        return try region()
      case "render":
        let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
        guard let path = parts.first else { throw ControlError(description: "render needs a png path") }
        return try render(to: (path as NSString).expandingTildeInPath, title: parts.count > 1 ? parts[1] : nil)
      case "quit":
        Task {
          try? await Task.sleep(for: .milliseconds(100))
          NSApp.terminate(nil)
        }
        return "ok"
      default:
        throw ControlError(description: "unknown command \(command); try help")
      }
    }

    /// The tab in front: the key window's, or the frontmost browser window's.
    private func currentTab() throws -> BrowserWindowController {
      let key = NSApp.keyWindow.map { $0.parent ?? $0 }
      let front = key.flatMap(controller(for:)) ?? NSApp.orderedWindows.lazy.compactMap(controller(for:)).first
      guard let tab = front ?? windows.last else { throw ControlError(description: "no window") }
      return tab
    }

    /// The frontmost window's frame view, toolbar and tab bar included, drawn off screen.
    private func render(to path: String, title: String?) throws -> String {
      // orderedWindows leaves out child panels such as Go to Folder: without a title, the key window wins.
      let window =
        title == nil && NSApp.keyWindow?.isVisible == true
        ? NSApp.keyWindow : NSApp.orderedWindows.first { $0.isVisible && (title.map($0.title.contains) ?? true) }
      guard let window, let view = window.contentView?.superview ?? window.contentView,
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      else { throw ControlError(description: "no window to render") }
      // With the screen asleep the window is never displayed, and tables only add rows when it is.
      window.displayIfNeeded()
      view.cacheDisplay(in: view.bounds, to: bitmap)
      guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw ControlError(description: "cannot encode the png")
      }
      try png.write(to: URL(fileURLWithPath: path))
      return path
    }

    // MARK: State

    private struct State: Encodable {
      var active: Bool
      /// The key window's class and its first responder's.
      var focus: String
      /// Titles of the other visible windows, front to back: Get Info...
      var others: [String]
      var windows: [Window]
    }

    private struct Window: Encodable {
      var frame: String
      var key: Bool
      var selectedTab: Int
      var tabs: [Tab]
      var sheet: [String]?
    }

    private struct Tab: Encodable {
      var folder: String
      /// The sidebar's places, volumes and tags, "⏏" after the ones it can eject.
      var sidebar: [String]
      var rows: Int
      /// Rows the table holds a view for, and the visible ones: a row shown without a view is blank.
      var rowViews: [Int]
      var visibleRows: String
      var selected: [String]
      var sort: String
      var canGoBack: Bool
      var canGoForward: Bool
      var search: String?
      var searchMode: String
      var searchDone: Bool?
      var status: String
      /// The copies and moves under way, while the bottom bar shows them.
      var transfer: String?
      /// The shown columns and their widths, then the visible width of the list.
      var columns: String
      /// With two panes: each one's folder, and the one in use (the others fields describe it).
      var panes: [String]?
      var activePane: Int?
      /// What the preview at the side shows, while it shows.
      var preview: [String]?
      var goToFolder: GoToFolder?
    }

    private struct GoToFolder: Encodable {
      var query: String
      var suggestions: [String]
      var selected: Int
    }

    private func controlState() -> State {
      State(
        active: NSApp.isActive,
        focus: NSApp.keyWindow.map {
          "\(type(of: $0)): \($0.firstResponder.map { String(describing: type(of: $0)) } ?? "none")"
        } ?? "no key window",
        others: NSApp.orderedWindows.filter { $0.isVisible && controller(for: $0) == nil && $0.parent == nil }.map(
          \.title),
        windows: tabGroups().map { group in
          let first = group[0].window
          let selected = first?.tabGroup?.selectedWindow ?? first
          return Window(
            frame: NSStringFromRect(first?.frame ?? .zero),
            key: group.contains { $0.window === NSApp.keyWindow || $0.window === NSApp.keyWindow?.parent },
            selectedTab: group.firstIndex { $0.window === selected } ?? 0,
            tabs: group.map(tabState),
            sheet: selected?.attachedSheet.map { Self.texts(in: $0.contentView) }
          )
        }
      )
    }

    /// Windows front to back, each with its tabs in order.
    private func tabGroups() -> [[BrowserWindowController]] {
      var seen = Set<ObjectIdentifier>()
      var groups: [[BrowserWindowController]] = []
      for window in NSApp.orderedWindows + windows.compactMap(\.window) {
        guard controller(for: window) != nil, !seen.contains(ObjectIdentifier(window)) else { continue }
        let group = (window.tabGroup?.windows ?? [window]).compactMap(controller(for:))
        seen.formUnion(group.compactMap(\.window).map(ObjectIdentifier.init))
        if !group.isEmpty { groups.append(group) }
      }
      return groups
    }

    private func tabState(_ tab: BrowserWindowController) -> Tab {
      let browser = tab.browser
      let panel = browser.goToFolderPanel
      return Tab(
        folder: tab.directory,
        sidebar: tab.sidebar.sections.flatMap(\.children).map { $0.title + ($0.ejectable ? " ⏏" : "") },
        rows: browser.table.numberOfRows,
        rowViews: rowViews(browser.table),
        visibleRows: NSStringFromRange(browser.table.rows(in: browser.table.visibleRect)),
        selected: browser.selectedPaths,
        sort: "\(browser.sortKey) \(browser.ascending ? "ascending" : "descending")",
        canGoBack: browser.history.canGoBack,
        canGoForward: browser.history.canGoForward,
        search: browser.search?.query,
        searchMode: "\(browser.searchMode)",
        searchDone: browser.search?.isDone,
        status: browser.statusLabel.stringValue,
        transfer: browser.transferStatus.isHidden ? nil : browser.transferStatus.label.stringValue,
        columns: browser.table.tableColumns.filter { !$0.isHidden }
          .map { "\($0.identifier.rawValue) \(Int($0.width))" }.joined(separator: ", ")
          + " in \(Int(browser.scrollView.contentView.bounds.width))",
        panes: tab.panes.count > 1 ? tab.panes.map(\.currentDirectory) : nil,
        activePane: tab.panes.count > 1 ? tab.panes.firstIndex { $0 === browser } : nil,
        preview: tab.showsPreview ? tab.preview.shown : nil,
        goToFolder: panel.map {
          GoToFolder(
            query: $0.field.stringValue, suggestions: $0.suggestions.map(\.path), selected: $0.table.selectedRow)
        }
      )
    }

    private func rowViews(_ table: NSTableView) -> [Int] {
      var indices: [Int] = []
      table.enumerateAvailableRowViews { _, index in indices.append(index) }
      return indices.sorted()
    }

    private static func texts(in view: NSView?) -> [String] {
      guard let view else { return [] }
      let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
      return (own + view.subviews.flatMap { texts(in: $0) }).filter { !$0.isEmpty }
    }

    // MARK: Menus and keys

    private func press(_ name: String) throws -> String {
      func find(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, !button.isHidden,
          [button.identifier?.rawValue, button.accessibilityLabel(), button.title].contains(name)
        {
          return button
        }
        return view.subviews.lazy.compactMap(find(in:)).first
      }
      let front = try NSApp.orderedWindows.first(where: \.isVisible) ?? currentTab().window
      guard let root = (front?.attachedSheet ?? front)?.contentView, let button = find(in: root) else {
        throw ControlError(description: "no button \(name) in the front window or its sheet")
      }
      button.performClick(nil)
      return "ok"
    }

    private func pick(_ title: String) throws -> String {
      func find(in view: NSView) -> NSPopUpButton? {
        if let popup = view as? NSPopUpButton, !popup.isHiddenOrHasHiddenAncestor, popup.itemTitles.contains(title) {
          return popup
        }
        return view.subviews.lazy.compactMap(find(in:)).first
      }
      let window = try NSApp.orderedWindows.first(where: \.isVisible) ?? currentTab().window
      guard let root = window?.contentView, let popup = find(in: root) else {
        throw ControlError(description: "no pop-up button with \(title) in the front window")
      }
      popup.selectItem(withTitle: title)
      if let action = popup.action { NSApp.sendAction(action, to: popup.target, from: popup) }
      return "ok"
    }

    private func performMenuItem(_ name: String) throws -> String {
      guard let menu = NSApp.mainMenu else { throw ControlError(description: "no menu") }
      func find(in menu: NSMenu) -> (NSMenu, Int)? {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        for (index, item) in menu.items.enumerated() {
          if item.title == name || item.action.map(NSStringFromSelector) == name { return (menu, index) }
          if let submenu = item.submenu, let found = find(in: submenu) { return found }
        }
        return nil
      }
      guard let (owner, index) = find(in: menu) else { throw ControlError(description: "no menu item \(name)") }
      try perform(owner.items[index], named: name)
      return "ok"
    }

    /// With the app active, the menu acts as clicked. Without (the screen locked, another app in
    /// front), no window is key and the menu would reach nothing: its action goes to the current
    /// window's responder chain instead.
    private func perform(_ item: NSMenuItem, named name: String) throws {
      guard NSApp.keyWindow == nil, let action = item.action else {
        // A menu validates its items when it opens: until then `isEnabled` may be stale.
        item.menu?.update()
        guard item.isEnabled else { throw ControlError(description: "\(name) is disabled") }
        item.menu.map { $0.performActionForItem(at: $0.index(of: item)) }
        return
      }
      guard let target = try item.target ?? responder(for: action) else {
        throw ControlError(description: "nothing handles \(name) in the current window")
      }
      let enabled =
        (target as? NSMenuItemValidation)?.validateMenuItem(item)
        ?? (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
      guard enabled else { throw ControlError(description: "\(name) is disabled") }
      NSApp.sendAction(action, to: target, from: item)
    }

    /// The first responder of the current window that handles `action`, up to the app delegate.
    private func responder(for action: Selector) throws -> AnyObject? {
      guard let window = try NSApp.orderedWindows.first(where: \.isVisible) ?? currentTab().window else { return nil }
      var next: NSResponder? = window.firstResponder
      while let responder = next {
        if responder.responds(to: action) { return responder }
        next = responder.nextResponder
      }
      let others: [AnyObject?] = [window.delegate, window.windowController, NSApp, NSApp.delegate]
      return others.compactMap { $0 }.first { $0.responds(to: action) }
    }

    /// The menu item a shortcut runs.
    private func menuItem(key: String, modifiers: NSEvent.ModifierFlags) -> NSMenuItem? {
      func find(in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
          if !item.keyEquivalent.isEmpty, item.keyEquivalent == key,
            item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == modifiers
          {
            return item
          }
          if let submenu = item.submenu, let found = find(in: submenu) { return found }
        }
        return nil
      }
      return NSApp.mainMenu.flatMap(find(in:))
    }

    private static let keyCodes: [Character: UInt16] = [
      "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
      "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
      "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
      "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    private static let namedKeys: [String: (String, UInt16)] = [
      "return": ("\r", 36), "tab": ("\t", 48), "space": (" ", 49), "delete": ("\u{7f}", 51), "escape": ("\u{1b}", 53),
      "left": (String(UnicodeScalar(UInt16(NSLeftArrowFunctionKey))!), 123),
      "right": (String(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!), 124),
      "down": (String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), 125),
      "up": (String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), 126),
    ]

    /// Sends a key down and up to the key window, as if typed. `literal` types `combo` as is.
    private func sendKey(_ combo: String, literal: Bool = false) throws {
      var modifiers: NSEvent.ModifierFlags = []
      var key = combo
      if !literal {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        key = parts.last ?? ""
        for part in parts.dropLast() {
          switch part {
          case "cmd", "command": modifiers.insert(.command)
          case "shift": modifiers.insert(.shift)
          case "opt", "option", "alt": modifiers.insert(.option)
          case "ctrl", "control": modifiers.insert(.control)
          default: throw ControlError(description: "unknown modifier \(part)")
          }
        }
      }
      let characters: String
      let keyCode: UInt16
      if let (named, code) = literal ? nil : Self.namedKeys[key] {
        (characters, keyCode) = (named, code)
      } else if key.count == 1, let character = key.first {
        let lower = Character(character.lowercased())
        // A menu's ⇧⌘G is "g" with the shift flag, not "G".
        characters = literal ? key : key.lowercased()
        keyCode = Self.keyCodes[lower] ?? 0
        if character.isUppercase { modifiers.insert(.shift) }
      } else {
        throw ControlError(description: "unknown key \(key)")
      }
      // Without a key window, and for ⇧⌘ combos: a made-up ⇧⌘F event runs ⌘F's item, not ⇧⌘F's.
      if NSApp.keyWindow == nil || modifiers.isSuperset(of: [.command, .shift]),
        !modifiers.isDisjoint(with: [.command, .control]),
        let item = menuItem(key: characters, modifiers: modifiers)
      {
        try perform(item, named: item.title)
        return
      }
      guard let window = try NSApp.keyWindow ?? NSApp.orderedWindows.first(where: \.isVisible) ?? currentTab().window
      else {
        throw ControlError(description: "no window")
      }
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(
          with: type,
          location: .zero,
          modifierFlags: modifiers,
          timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber,
          context: nil,
          characters: characters,
          charactersIgnoringModifiers: characters,
          isARepeat: false,
          keyCode: keyCode
        )
        guard let event else { continue }
        // Plain keys go to the window: through NSApp, menu items such as Emoji & Symbols (fn-E) catch them.
        if modifiers.isDisjoint(with: [.command, .control]) { window.sendEvent(event) } else { NSApp.sendEvent(event) }
      }
    }

    // MARK: Waiting and capture

    /// Until reloads are done and searches walked everything, then a frame for the table.
    private func settle(timeout: Duration) async {
      let deadline = ContinuousClock.now + timeout
      for tab in windows { await tab.browser.settled() }
      while ContinuousClock.now < deadline, windows.contains(where: { $0.browser.search?.isDone == false }) {
        try? await Task.sleep(for: .milliseconds(50))
      }
      try? await Task.sleep(for: .milliseconds(200))
    }

    /// The current window and the panels over it, in screen coordinates from the top left, for
    /// `screencapture -R`. The shell captures: the app would need the Screen Recording permission.
    private func region() throws -> String {
      guard let window = try currentTab().window, let screen = NSScreen.screens.first else {
        throw ControlError(description: "no window")
      }
      window.displayIfNeeded()
      let frame = (window.childWindows ?? []).reduce(window.frame) { $0.union($1.frame) }
      return "\(Int(frame.minX)),\(Int(screen.frame.maxY - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
    }
  }
#endif
