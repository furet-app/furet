import AppKit
import FuretCore

/// Where Go to Folder goes: a folder, and the file to select in it when a file's path was typed.
struct GoToDestination: Equatable {
  var folder: String
  var file: String?
}

/// Go to Folder (⌘P or ⇧⌘G): a field over the window that suggests folders as you type, the most
/// visited first, and completes typed paths ("/", "~"). Return goes to the selected folder,
/// ⌘Return opens it in a new tab, Tab completes it, Escape closes.
final class GoToFolderController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource,
  NSTableViewDelegate
{
  static let limit: UInt32 = 8
  private static let width: CGFloat = 600
  private static let rowHeight: CGFloat = 44
  private static let fieldHeight: CGFloat = 56
  /// Space above and below the rows.
  private static let listInset: CGFloat = 6
  private static let footerHeight: CGFloat = 32

  let field = NSTextField()
  let table = NSTableView()
  private let scrollView = NSScrollView()
  private let separator = NSBox()
  /// Says why the list is empty: nothing matches, or Return goes to the file typed.
  private let message = NSTextField(labelWithString: "")
  private(set) var suggestions: [FolderSuggestion] = []
  private let store: Store
  private let here: String?
  private let choose: (GoToDestination, Bool) -> Void
  private var generation = 0
  /// The query `suggestions` were found for.
  private var shownQuery: String?
  /// A Return typed before the suggestions caught up with the field; carries `newTab`.
  private var pendingGo: Bool?
  private var closed = false
  var didClose: (() -> Void)?

  init(store: Store, here: String?, choose: @escaping (GoToDestination, _ newTab: Bool) -> Void) {
    self.store = store
    self.here = here
    self.choose = choose
    let panel = GoToFolderPanel(
      contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.fieldHeight),
      styleMask: [.titled, .fullSizeContentView],
      backing: .buffered,
      defer: true
    )
    super.init(window: panel)
    panel.titlebarAppearsTransparent = true
    panel.titleVisibility = .hidden
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      panel.standardWindowButton(button)?.isHidden = true
    }
    panel.isMovable = false
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = true
    panel.delegate = self
    panel.commandReturn = { [weak self] in self?.go(newTab: true) }
    layout(in: panel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func layout(in panel: NSPanel) {
    let background = NSVisualEffectView()
    background.material = .popover
    background.state = .active
    background.blendingMode = .behindWindow
    panel.contentView = background

    let icon = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
    icon.symbolConfiguration = .init(pointSize: 17, weight: .medium)
    icon.contentTintColor = .secondaryLabelColor

    field.placeholderString = String(localized: "Go to Folder", bundle: .module)
    field.setAccessibilityIdentifier("goToFolder")
    field.font = .systemFont(ofSize: 20)
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.cell?.lineBreakMode = .byTruncatingHead
    field.delegate = self

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
    table.addTableColumn(column)
    table.headerView = nil
    table.style = .plain
    table.rowHeight = Self.rowHeight
    table.intercellSpacing = .zero
    table.backgroundColor = .clear
    table.refusesFirstResponder = true
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.action = #selector(clicked)
    scrollView.documentView = table
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = false
    // The panel fits every suggestion: nothing to scroll, not even a bounce.
    scrollView.verticalScrollElasticity = .none
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets = NSEdgeInsets(top: Self.listInset, left: 0, bottom: Self.listInset, right: 0)
    separator.boxType = .separator
    message.font = .systemFont(ofSize: 13)
    message.textColor = .secondaryLabelColor
    message.lineBreakMode = .byTruncatingMiddle
    let footer = Self.footer()

    for view in [icon, field, separator, scrollView, message, footer] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      background.addSubview(view)
    }
    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
      icon.centerYAnchor.constraint(equalTo: background.topAnchor, constant: Self.fieldHeight / 2),
      field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
      field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),
      field.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
      separator.leadingAnchor.constraint(equalTo: background.leadingAnchor),
      separator.trailingAnchor.constraint(equalTo: background.trailingAnchor),
      separator.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.fieldHeight),
      scrollView.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 8),
      scrollView.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -8),
      // Under the field: the separator lies over the space above the first row.
      scrollView.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.fieldHeight),
      scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),
      message.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
      message.trailingAnchor.constraint(lessThanOrEqualTo: background.trailingAnchor, constant: -20),
      message.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
      footer.leadingAnchor.constraint(equalTo: background.leadingAnchor),
      footer.trailingAnchor.constraint(equalTo: background.trailingAnchor),
      footer.bottomAnchor.constraint(equalTo: background.bottomAnchor),
      footer.heightAnchor.constraint(equalToConstant: Self.footerHeight),
    ])
  }

  /// The keys the panel answers to, under the list.
  private static func footer() -> NSView {
    let hints = [
      ("↩", String(localized: "Open", bundle: .module)),
      ("⌘↩", String(localized: "Open in New Tab", bundle: .module)),
      ("⇥", String(localized: "Complete", bundle: .module)),
    ]
    let items = hints.map { key, action in
      let label = NSTextField(labelWithString: action)
      label.font = .systemFont(ofSize: 11)
      label.textColor = .secondaryLabelColor
      let item = NSStackView(views: [KeyCap(key), label])
      item.spacing = 6
      return item
    }
    let keys = NSStackView(views: items)
    keys.spacing = 18
    let line = NSBox()
    line.boxType = .separator
    let footer = NSView()
    for view in [line, keys] {
      view.translatesAutoresizingMaskIntoConstraints = false
      footer.addSubview(view)
    }
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
      line.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
      line.topAnchor.constraint(equalTo: footer.topAnchor),
      keys.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
      keys.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
    ])
    return footer
  }

  /// Shows over the top of `window`, under its toolbar, with the most visited folders.
  func show(over window: NSWindow) {
    guard let panel = self.window else { return }
    let width = min(Self.width, window.frame.width - 40)
    panel.setFrame(
      NSRect(
        x: window.frame.midX - width / 2,
        y: window.frame.maxY - 90 - Self.height(rows: 1),
        width: width,
        height: Self.height(rows: 1)
      ),
      display: false
    )
    window.addChildWindow(panel, ordered: .above)
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(field)
    Task { await update() }
  }

  override func close() {
    guard !closed else { return }
    closed = true
    window?.parent?.removeChildWindow(window!)
    super.close()
    didClose?()
  }

  func windowDidResignKey(_ notification: Notification) { close() }

  // MARK: Suggestions

  func controlTextDidChange(_ notification: Notification) {
    Task { await update() }
  }

  /// Asks the core for the field's suggestions; a later keystroke wins.
  func update() async {
    generation += 1
    let generation = generation
    let (store, query, here, limit) = (store, field.stringValue, here, Self.limit)
    let (places, home) = (Place.allCases.map(\.path), AppController.home)
    let found = await Task.detached {
      store.jump(query: query, here: here, places: places, home: home, limit: limit)
    }.value
    guard generation == self.generation, !closed else { return }
    suggestions = found
    shownQuery = query
    table.reloadData()
    if !found.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
    message.stringValue = found.isEmpty ? Self.emptyMessage(for: query) : ""
    resize()
    scrollToTop()
    if let newTab = pendingGo {
      pendingGo = nil
      go(newTab: newTab)
    }
  }

  private static func height(rows: Int) -> CGFloat {
    fieldHeight + CGFloat(rows) * rowHeight + listInset * 2 + footerHeight
  }

  /// What the list says when it has no folder for `query`.
  private static func emptyMessage(for query: String) -> String {
    let typed = (query.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
    var isDirectory: ObjCBool = false
    if typed.hasPrefix("/"), FileManager.default.fileExists(atPath: typed, isDirectory: &isDirectory),
      !isDirectory.boolValue
    {
      let name = FileManager.default.displayName(atPath: typed)
      return String(localized: "Return shows \(name) in its folder", bundle: .module)
    }
    return String(localized: "No folder matches", bundle: .module)
  }

  /// Grows down from the field to fit the suggestions, or the message saying there are none.
  private func resize() {
    guard let panel = window else { return }
    var frame = panel.frame
    let height = Self.height(rows: max(suggestions.count, 1))
    frame.origin.y += frame.height - height
    frame.size.height = height
    panel.setFrame(frame, display: true)
  }

  // MARK: Keys

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveDown(_:)): move(1)
    case #selector(NSResponder.moveUp(_:)): move(-1)
    case #selector(NSResponder.insertNewline(_:)): go(newTab: false)
    case #selector(NSResponder.insertTab(_:)): complete()
    case #selector(NSResponder.cancelOperation(_:)): close()
    default: return false
    }
    return true
  }

  private func move(_ step: Int) {
    guard !suggestions.isEmpty else { return }
    let row = min(max(table.selectedRow + step, 0), suggestions.count - 1)
    table.selectRowIndexes([row], byExtendingSelection: false)
  }

  /// Shows the space above the first row, which a reload scrolls away.
  private func scrollToTop() {
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: -Self.listInset))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }

  /// Puts the selected folder in the field, ready for its subfolders.
  private func complete() {
    guard suggestions.indices.contains(table.selectedRow) else { return }
    field.stringValue = (suggestions[table.selectedRow].path as NSString).abbreviatingWithTildeInPath + "/"
    field.currentEditor()?.moveToEndOfDocument(nil)
    Task { await update() }
  }

  /// A typed file path goes to its folder and selects it; otherwise the selected suggestion.
  func go(newTab: Bool) {
    guard shownQuery == field.stringValue else {
      pendingGo = newTab
      return
    }
    let typed = (field.stringValue.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
    var isDirectory: ObjCBool = false
    let destination: GoToDestination
    if typed.hasPrefix("/"), FileManager.default.fileExists(atPath: typed, isDirectory: &isDirectory),
      !isDirectory.boolValue
    {
      destination = GoToDestination(folder: (typed as NSString).deletingLastPathComponent, file: typed)
    } else if suggestions.indices.contains(table.selectedRow) {
      destination = GoToDestination(folder: suggestions[table.selectedRow].path)
    } else {
      NSSound.beep()
      return
    }
    close()
    choose(destination, newTab)
  }

  @objc private func clicked() {
    guard suggestions.indices.contains(table.clickedRow) else { return }
    close()
    choose(
      GoToDestination(folder: suggestions[table.clickedRow].path),
      NSApp.currentEvent?.modifierFlags.contains(.command) == true
    )
  }

  // MARK: Table

  func numberOfRows(in tableView: NSTableView) -> Int { suggestions.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let identifier = NSUserInterfaceItemIdentifier("suggestion")
    let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SuggestionCell ?? SuggestionCell()
    cell.identifier = identifier
    cell.show(suggestions[row])
    return cell
  }

  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
    SuggestionRowView()
  }
}

/// ⌘Return reaches the panel as a key equivalent, before the field.
final class GoToFolderPanel: NSPanel {
  var commandReturn: (() -> Void)?

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if modifiers == .command, event.charactersIgnoringModifiers == "\r", let commandReturn {
      commandReturn()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

/// A key as the footer shows it: its symbol in a rounded box.
private final class KeyCap: NSView {
  init(_ key: String) {
    super.init(frame: .zero)
    let label = NSTextField(labelWithString: key)
    label.font = .systemFont(ofSize: 11, weight: .medium)
    label.textColor = .secondaryLabelColor
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: centerXAnchor),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
      label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 5),
      heightAnchor.constraint(equalToConstant: 18),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 20),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.labelColor.withAlphaComponent(0.08).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
  }
}

/// The field keeps focus, so the selection is a quiet fill under normal label colors.
private final class SuggestionRowView: NSTableRowView {
  override func drawSelection(in dirtyRect: NSRect) {
    guard selectionHighlightStyle != .none else { return }
    NSColor.labelColor.withAlphaComponent(0.1).setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill()
  }
}

/// A folder's icon and name, and its path in smaller type, the characters the query matched in color.
private final class SuggestionCell: NSTableCellView {
  private static let nameFont = NSFont.systemFont(ofSize: 14, weight: .medium)
  private static let locationFont = NSFont.systemFont(ofSize: 11)
  private static let ago: RelativeDateTimeFormatter = {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    formatter.dateTimeStyle = .named
    return formatter
  }()

  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let location = NSTextField(labelWithString: "")
  /// When the folder was last opened: why it ranks where it does.
  private let visited = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    location.textColor = .secondaryLabelColor
    visited.font = .systemFont(ofSize: 11)
    visited.textColor = .tertiaryLabelColor
    visited.setContentCompressionResistancePriority(.required, for: .horizontal)
    visited.translatesAutoresizingMaskIntoConstraints = false
    addSubview(visited)
    let text = NSStackView(views: [name, location])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 1
    let row = NSStackView(views: [icon, text])
    row.spacing = 10
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      icon.widthAnchor.constraint(equalToConstant: 26),
      icon.heightAnchor.constraint(equalToConstant: 26),
      row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      row.trailingAnchor.constraint(lessThanOrEqualTo: visited.leadingAnchor, constant: -12),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
      visited.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      visited.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func show(_ suggestion: FolderSuggestion) {
    let path = suggestion.path
    let scalars = path.unicodeScalars
    let nameAt =
      path == "/" ? 0 : (scalars.lastIndex(of: "/").map { scalars.distance(from: scalars.startIndex, to: $0) + 1 } ?? 0)
    let matches = suggestion.matches.map(Int.init)
    icon.image = NSWorkspace.shared.icon(forFile: path)

    // A localized name ("Applications" in another language) has no matches to show.
    let displayName = FileManager.default.displayName(atPath: path)
    let inName =
      displayName == String(scalars.dropFirst(nameAt)) ? matches.filter { $0 >= nameAt }.map { $0 - nameAt } : []
    name.attributedStringValue = Self.highlight(
      displayName, at: inName, font: Self.nameFont, matchFont: .systemFont(ofSize: 14, weight: .bold),
      color: .labelColor, lineBreak: .byTruncatingTail)

    // The whole path, under home as "~"; it shows the matches above the name.
    let home = AppController.home
    let homeLength = home.unicodeScalars.count
    let underHome = path == home || path.hasPrefix(home + "/")
    let shown = underHome ? "~" + String(scalars.dropFirst(homeLength)) : path
    let inPath =
      underHome
      ? matches.filter { $0 >= homeLength && $0 < nameAt }.map { $0 - homeLength + 1 } : matches.filter { $0 < nameAt }
    location.attributedStringValue = Self.highlight(
      shown, at: inPath, font: Self.locationFont, matchFont: .systemFont(ofSize: 11, weight: .semibold),
      color: .secondaryLabelColor, lineBreak: .byTruncatingMiddle)
    location.isHidden = path == "/"
    // Under a minute reads "now", not "3 sec. ago".
    let now = Date.now.timeIntervalSince1970
    visited.stringValue =
      suggestion.visited.map {
        let age = TimeInterval($0) - now
        return Self.ago.localizedString(fromTimeInterval: age > -60 ? 0 : age)
      } ?? ""
  }

  /// `text` with the characters at `indices` (Unicode scalars) in the accent color.
  private static func highlight(
    _ text: String, at indices: [Int], font: NSFont, matchFont: NSFont, color: NSColor,
    lineBreak: NSLineBreakMode
  ) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = lineBreak
    let result = NSMutableAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    let matched = Set(indices)
    var offset = 0
    for (index, scalar) in text.unicodeScalars.enumerated() {
      let length = scalar.utf16.count
      if matched.contains(index) {
        result.addAttributes(
          [.font: matchFont, .foregroundColor: NSColor.controlAccentColor],
          range: NSRange(location: offset, length: length))
      }
      offset += length
    }
    return result
  }
}
