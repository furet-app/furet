import AppKit
import FuretCore

/// Folders shown inline under their row, like Finder's list view.
extension BrowserController {
  private var selectedRows: [Row] {
    table.selectedRowIndexes.compactMap { row($0) }
  }

  /// →: shows the selected folders' content; with ⌥, the content of every folder inside too.
  func expandSelection(recursive: Bool) {
    let folders = selectedRows.filter { Format.isFolder($0) && (recursive || !$0.expanded) }.map(\.path)
    guard !folders.isEmpty else { return }
    Task { await setExpanded(folders, true, recursive: recursive) }
  }

  /// ←: hides the selected folders' content, or else selects the folders the rows are in.
  func collapseSelection() {
    let rows = selectedRows
    let expanded = rows.filter(\.expanded).map(\.path)
    if !expanded.isEmpty {
      Task { await setExpanded(expanded, false) }
      return
    }
    let parents = rows.filter { $0.depth > 0 }.map { ($0.path as NSString).deletingLastPathComponent }
    guard !parents.isEmpty, let listing else { return }
    let indices = listing.indicesOf(paths: parents).map { Int($0) }
    table.selectRowIndexes(IndexSet(indices), byExtendingSelection: false)
    if let first = indices.first { table.scrollRowToVisible(first) }
  }

  /// A folder's triangle; ⌥-click expands or collapses every folder inside too.
  @objc func disclosureClicked(_ sender: NSButton) {
    let index = table.row(for: sender)
    guard index >= 0, let entry = row(index) else { return }
    let recursive = NSApp.currentEvent?.modifierFlags.contains(.option) == true
    Task { await setExpanded([entry.path], !entry.expanded, recursive: recursive) }
  }

  /// Reads the folders to show off the main thread. Rows hidden by a collapse hand their
  /// selection to the folder that hid them.
  func setExpanded(_ paths: [String], _ expand: Bool, recursive: Bool = false) async {
    guard let current = listing, search?.showsResults != true else { return }
    let (key, ascending) = (sortKey, self.ascending)
    let next = await Task.detached {
      expand
        ? current.expanded(paths: paths, recursive: recursive, key: key, ascending: ascending)
        : current.collapsed(paths: paths)
    }.value
    guard listing === current else { return }
    var select = selectedPaths
    if !expand {
      select = select.map { path in paths.first { path.hasPrefix($0 + "/") } ?? path }
    }
    replace(with: next, select: select, keepRowViews: true)
    watcher?.inside = Set(next.expandedPaths())
  }
}
