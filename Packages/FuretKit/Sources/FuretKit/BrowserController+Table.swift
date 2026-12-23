import AppKit
import FuretCore

extension BrowserController: NSTableViewDataSource, NSTableViewDelegate {
  func numberOfRows(in tableView: NSTableView) -> Int {
    Int(listing?.len() ?? 0)
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
    guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue), let entry = row(index)
    else { return nil }
    let cell =
      tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTableCellView
      ?? makeCell(tableColumn.identifier, column)
    fill(cell, column, entry)
    return cell
  }

  private func makeCell(_ identifier: NSUserInterfaceItemIdentifier, _ column: Column) -> FileCell {
    let cell = FileCell(identifier: identifier, withIcon: column == .name, alignment: column == .size ? .right : .left)
    cell.disclosure?.target = self
    cell.disclosure?.action = #selector(disclosureClicked(_:))
    return cell
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
      let sortKey = Column(rawValue: key)?.sortKey
    else { return }
    headerSortChanged(sortKey, ascending: descriptor.ascending)
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    updateStatus()
    if search?.showsResults == true { showSelectedPath() }
    refreshPreview()
  }

  func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row index: Int) -> String? {
    row(index)?.name
  }

  func tableView(
    _ tableView: NSTableView,
    nextTypeSelectMatchFromRow startRow: Int,
    toRow endRow: Int,
    for searchString: String
  ) -> Int {
    listing?.findPrefix(prefix: searchString).map { Int($0) } ?? -1
  }

  // MARK: Drag out

  func tableView(_ tableView: NSTableView, pasteboardWriterForRow index: Int) -> (any NSPasteboardWriting)? {
    row(index).map { NSURL(fileURLWithPath: $0.path) }
  }

  // MARK: Drop in

  func tableView(
    _ tableView: NSTableView,
    validateDrop info: any NSDraggingInfo,
    proposedRow index: Int,
    proposedDropOperation dropOperation: NSTableView.DropOperation
  ) -> NSDragOperation {
    guard let target = dropTarget(tableView, row: index, operation: dropOperation) else { return [] }
    return DropRules.operation(for: info, into: target)
  }

  func tableView(
    _ tableView: NSTableView,
    acceptDrop info: any NSDraggingInfo,
    row index: Int,
    dropOperation: NSTableView.DropOperation
  ) -> Bool {
    guard let target = index >= 0 ? row(index)?.path : listing?.dir() else { return false }
    let operation = DropRules.operation(for: info, into: target)
    guard !operation.isEmpty else { return false }
    drop(DropRules.urls(info).map(\.path), into: target, operation: operation)
    return true
  }

  /// What a drop in the list or on a sidebar folder does, with undo.
  func drop(_ paths: [String], into target: String, operation: NSDragOperation) {
    switch operation {
    case .move: Task { await operations.move(paths, into: target) }
    case .copy: Task { await operations.copy(paths, into: target) }
    case .link: operations.makeAliases(paths, into: target)
    default: break
    }
  }

  /// A folder row under the pointer, or else the folder shown (the whole table highlights).
  private func dropTarget(_ tableView: NSTableView, row index: Int, operation: NSTableView.DropOperation) -> String? {
    if operation == .on, let entry = row(index), Format.isFolder(entry) { return entry.path }
    tableView.setDropRow(-1, dropOperation: .on)
    return listing?.dir()
  }
}
