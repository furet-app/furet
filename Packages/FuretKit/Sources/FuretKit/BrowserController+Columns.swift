import AppKit

/// The list's columns: the header's menu shows or hides them for every window, like Finder's,
/// and the one the folder is sorted by always shows.
extension BrowserController {
  static let columnsDidChange = Notification.Name("FuretColumnsDidChange")

  var hiddenColumns: Set<Column> {
    Set(((try? store.hiddenColumns()) ?? [Column.added.rawValue]).compactMap(Column.init(rawValue:)))
  }

  @objc func updateColumns() {
    let hidden = hiddenColumns
    for column in Column.optional {
      setColumn(column, shown: !hidden.contains(column) || column.sortKey == sortKey)
    }
  }

  /// A column shown takes its width from the name column, so the others keep theirs.
  func setColumn(_ column: Column, shown: Bool) {
    guard let tableColumn = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(column.rawValue)),
      let name = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue)),
      tableColumn.isHidden == shown
    else { return }
    if shown {
      name.width -= min(tableColumn.width, max(0, name.width - 200))
      tableColumn.isHidden = false
    } else {
      tableColumn.isHidden = true
      name.width += min(tableColumn.width, max(0, Column.name.width - name.width))
    }
  }

  func fillColumnsMenu(_ menu: NSMenu) {
    for column in Column.optional {
      let item = menu.addItem(withTitle: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = column.rawValue
    }
  }

  @objc func toggleColumn(_ sender: NSMenuItem) {
    guard let column = (sender.representedObject as? String).flatMap(Column.init(rawValue:)) else { return }
    var hidden = hiddenColumns
    if hidden.remove(column) == nil { hidden.insert(column) }
    do {
      try store.setHiddenColumns(columns: hidden.map(\.rawValue).sorted())
    } catch {
      log.error("cannot save the columns: \(FileOperations.message(error), privacy: .public)")
    }
    NotificationCenter.default.post(name: Self.columnsDidChange, object: nil)
  }

  /// The sorted column stays: hiding it would hide what orders the list.
  func validateColumnItem(_ item: NSMenuItem) -> Bool {
    guard let column = (item.representedObject as? String).flatMap(Column.init(rawValue:)) else { return false }
    item.state = hiddenColumns.contains(column) && column.sortKey != sortKey ? .off : .on
    return column.sortKey != sortKey
  }
}
