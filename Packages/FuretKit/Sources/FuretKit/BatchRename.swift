import AppKit
import FuretCore

/// Rename with several items selected (Furet Pro): Finder's Rename sheet, with each new name
/// shown and checked before anything changes.
final class BatchRenameController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate,
  NSTextFieldDelegate
{
  enum Mode: Int, CaseIterable {
    case replace, add, format

    var title: String {
      switch self {
      case .replace: String(localized: "Replace Text", bundle: .module)
      case .add: String(localized: "Add Text", bundle: .module)
      case .format: String(localized: "Format", bundle: .module)
      }
    }
  }

  let paths: [String]
  private(set) var preview = RenamePreview(names: [], problems: [])
  private let rename: ([String]) -> Void

  let modes = NSPopUpButton()
  let find = NSTextField()
  let replacement = NSTextField()
  let text = NSTextField()
  let name = NSTextField()
  let start = NSTextField(string: "1")
  /// After or before the name: one in Add Text, one in Format.
  let addPosition = NSPopUpButton()
  let formatPosition = NSPopUpButton()
  let pad = NSButton(
    checkboxWithTitle: String(localized: "Pad numbers with zeros", bundle: .module), target: nil, action: nil)
  private var grids: [Mode: NSGridView] = [:]
  let table = NSTableView()
  let summary = NSTextField(wrappingLabelWithString: "")
  let renameButton = NSButton()

  var mode: Mode { Mode(rawValue: modes.indexOfSelectedItem) ?? .replace }

  /// `rename` gets the new names, in the order of `paths`.
  init(paths: [String], rename: @escaping ([String]) -> Void) {
    self.paths = paths
    self.rename = rename
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 560, height: 460), styleMask: [.titled], backing: .buffered, defer: true)
    window.setAccessibilityIdentifier("batchRename")
    super.init(window: window)
    build()
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  // MARK: Content

  private func build() {
    modes.addItems(withTitles: Mode.allCases.map(\.title))
    modes.target = self
    for position in [addPosition, formatPosition] {
      position.addItems(withTitles: [
        String(localized: "after name", bundle: .module), String(localized: "before name", bundle: .module),
      ])
      position.target = self
      position.action = #selector(optionChanged)
    }
    modes.action = #selector(modeChanged)
    pad.target = self
    pad.action = #selector(optionChanged)
    for (field, id) in [(find, "find"), (replacement, "replacement"), (text, "text"), (name, "name"), (start, "start")]
    {
      field.delegate = self
      field.setAccessibilityIdentifier(id)
    }
    find.placeholderString = String(localized: "Find", bundle: .module)
    text.placeholderString = String(localized: "Text", bundle: .module)
    name.placeholderString = String(localized: "Name", bundle: .module)
    grids[.replace] = grid([
      [label("Find:"), find],
      [label("Replace with:"), replacement],
    ])
    grids[.add] = grid([
      [label("Text:"), text],
      [label("Where:"), addPosition],
    ])
    grids[.format] = grid([
      [label("Name:"), name],
      [label("Where:"), formatPosition],
      [label("Start numbers at:"), start],
      [NSView(), pad],
    ])

    let options = NSStackView(views: [modes] + Mode.allCases.compactMap { grids[$0] })
    options.orientation = .vertical
    options.alignment = .leading
    options.spacing = 10

    for (id, title) in [
      ("old", String(localized: "Name", bundle: .module)), ("new", String(localized: "New Name", bundle: .module)),
    ] {
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
      column.title = title
      column.width = 250
      table.addTableColumn(column)
    }
    table.setAccessibilityIdentifier("renamePreview")
    table.usesAlternatingRowBackgroundColors = true
    table.dataSource = self
    table.delegate = self
    let scroll = NSScrollView()
    scroll.documentView = table
    scroll.hasVerticalScroller = true
    scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
    summary.textColor = .systemRed

    let cancel = NSButton(
      title: String(localized: "Cancel", bundle: .module), target: self, action: #selector(cancel(_:)))
    cancel.keyEquivalent = "\u{1b}"
    renameButton.title = String(localized: "Rename", bundle: .module)
    renameButton.bezelStyle = .push
    renameButton.target = self
    renameButton.action = #selector(confirm)
    renameButton.keyEquivalent = "\r"
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let buttons = NSStackView(views: [spacer, cancel, renameButton])

    let stack = NSStackView(views: [options, scroll, summary, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    for view in [scroll, buttons, summary] {
      view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
    }
    stack.widthAnchor.constraint(equalToConstant: 560).isActive = true
    window?.contentView = stack
  }

  private func label(_ title: String.LocalizationValue) -> NSTextField {
    NSTextField(labelWithString: String(localized: title, bundle: .module))
  }

  private func grid(_ rows: [[NSView]]) -> NSGridView {
    let grid = NSGridView(views: rows)
    grid.column(at: 0).xPlacement = .trailing
    grid.rowAlignment = .firstBaseline
    grid.columnSpacing = 8
    grid.rowSpacing = 8
    for row in rows { (row.last as? NSTextField)?.widthAnchor.constraint(equalToConstant: 300).isActive = true }
    return grid
  }

  // MARK: Preview

  var rule: RenameRule {
    let before = (mode == .add ? addPosition : formatPosition).indexOfSelectedItem == 1
    switch mode {
    case .replace: return .replace(find: find.stringValue, with: replacement.stringValue)
    case .add: return .add(text: text.stringValue, before: before)
    case .format:
      return .format(
        name: name.stringValue, start: UInt32(max(0, start.integerValue)), pad: pad.state == .on, before: before)
    }
  }

  /// Something to rename, and every new name usable.
  var canRename: Bool {
    preview.problems.allSatisfy { $0 == nil }
      && zip(paths, preview.names).contains { ($0 as NSString).lastPathComponent != $1 }
  }

  func update() {
    for (mode, grid) in grids { grid.isHidden = mode != self.mode }
    preview = previewRenames(paths: paths, rule: rule)
    table.reloadData()
    let problems = Set(preview.problems.compactMap { $0 })
    summary.stringValue =
      if problems.contains(.invalid) {
        String(localized: "Some new names aren't allowed.", bundle: .module)
      } else if problems.contains(.duplicate) {
        String(localized: "Some items would get the same name.", bundle: .module)
      } else if problems.contains(.taken) {
        String(localized: "Some new names are already taken.", bundle: .module)
      } else {
        ""
      }
    summary.isHidden = summary.stringValue.isEmpty
    renameButton.isEnabled = canRename
    if let window, let content = window.contentView { window.setContentSize(content.fittingSize) }
  }

  @objc private func optionChanged() { update() }

  @objc private func modeChanged() {
    update()
    let first: [Mode: NSTextField] = [.replace: find, .add: text, .format: name]
    window?.makeFirstResponder(first[mode])
  }

  func controlTextDidChange(_ notification: Notification) { update() }

  func numberOfRows(in tableView: NSTableView) -> Int { paths.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let id = tableColumn?.identifier ?? NSUserInterfaceItemIdentifier("old")
    let cell =
      tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField
      ?? {
        let field = NSTextField(labelWithString: "")
        field.identifier = id
        field.lineBreakMode = .byTruncatingMiddle
        return field
      }()
    let old = (paths[row] as NSString).lastPathComponent
    if id.rawValue == "old" {
      cell.stringValue = old
      cell.textColor = .labelColor
    } else {
      let new = row < preview.names.count ? preview.names[row] : old
      let problem = row < preview.problems.count ? preview.problems[row] : nil
      cell.stringValue = new
      cell.textColor = problem != nil ? .systemRed : new == old ? .secondaryLabelColor : .labelColor
    }
    return cell
  }

  // MARK: Actions

  @objc func confirm() {
    guard canRename else { return }
    let names = preview.names
    end()
    rename(names)
  }

  @objc func cancel(_ sender: Any?) { end() }

  private func end() {
    guard let window else { return }
    if let parent = window.sheetParent { parent.endSheet(window) } else { window.close() }
  }
}
