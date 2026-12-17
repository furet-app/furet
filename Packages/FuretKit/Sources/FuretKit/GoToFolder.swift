import AppKit
import FuretCore

/// Where Go to Folder goes: a folder, and the file to select in it when a file's path was typed.
struct GoToDestination: Equatable {
  var folder: String
  var file: String?
}

/// Go to Folder (⇧⌘G): a field over the window that suggests folders as you type, the most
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

  let field = NSTextField()
  let table = NSTableView()
  private let scrollView = NSScrollView()
  private let separator = NSBox()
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
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.contentInsets = NSEdgeInsets(top: Self.listInset, left: 0, bottom: Self.listInset, right: 0)
    separator.boxType = .separator

    for view in [icon, field, separator, scrollView] as [NSView] {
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
      scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
      scrollView.bottomAnchor.constraint(equalTo: background.bottomAnchor),
    ])
  }

  /// Shows over the top of `window`, under its toolbar, with the most visited folders.
  func show(over window: NSWindow) {
    guard let panel = self.window else { return }
    let width = min(Self.width, window.frame.width - 40)
    panel.setFrame(
      NSRect(
        x: window.frame.midX - width / 2,
        y: window.frame.maxY - 90 - Self.fieldHeight,
        width: width,
        height: Self.fieldHeight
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
    resize()
    reveal(0)
    if let newTab = pendingGo {
      pendingGo = nil
      go(newTab: newTab)
    }
  }

  /// Grows down from the field to fit the suggestions.
  private func resize() {
    guard let panel = window else { return }
    let list = suggestions.isEmpty ? 0 : CGFloat(suggestions.count) * Self.rowHeight + Self.listInset * 2
    separator.isHidden = suggestions.isEmpty
    var frame = panel.frame
    let height = Self.fieldHeight + list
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
    reveal(row)
  }

  /// Scrolls to `row`; the first one with the space above it.
  private func reveal(_ row: Int) {
    guard row == 0 else { return table.scrollRowToVisible(row) }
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

  private let icon = NSImageView()
  private let name = NSTextField(labelWithString: "")
  private let location = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    location.textColor = .secondaryLabelColor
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
      row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
      row.centerYAnchor.constraint(equalTo: centerYAnchor),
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
