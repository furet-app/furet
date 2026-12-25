import AppKit
import FuretCore

/// Standard places for the Go menu and the sidebar.
enum Place: CaseIterable {
  case home, desktop, documents, downloads, applications

  var path: String {
    let manager = FileManager.default
    return switch self {
    case .home: manager.homeDirectoryForCurrentUser.path
    case .desktop: manager.urls(for: .desktopDirectory, in: .userDomainMask)[0].path
    case .documents: manager.urls(for: .documentDirectory, in: .userDomainMask)[0].path
    case .downloads: manager.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
    case .applications: "/Applications"
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .desktop: "menubar.dock.rectangle"
    case .documents: "doc"
    case .downloads: "arrow.down.circle"
    case .applications: "app.dashed"
    }
  }
}

/// An app offered in Open With, and what it opens.
final class OpenWithChoice: NSObject {
  let app: URL
  let paths: [String]

  init(app: URL, paths: [String]) {
    self.app = app
    self.paths = paths
  }
}

extension BrowserController: NSMenuDelegate, NSTextFieldDelegate, NSUserInterfaceValidations {
  /// What an action applies to: the items a context menu was opened on, or else the selection.
  private func targets(_ sender: Any?) -> [String] {
    (sender as? NSMenuItem)?.representedObject as? [String] ?? selectedPaths
  }

  private var dir: String? { listing?.dir() }

  // MARK: File menu

  @objc func newFolder(_ sender: Any?) {
    guard let dir else { return }
    Task {
      guard let folder = await operations.newFolder(in: dir) else { return }
      await settled()
      beginRename(folder)
    }
  }

  @objc func openSelection(_ sender: Any?) {
    open(targets(sender))
  }

  /// ⌘-double-click opens a folder in a new tab, like Finder.
  @objc func openClicked() {
    guard table.clickedRow >= 0, let entry = row(table.clickedRow) else { return }
    if NSApp.currentEvent?.modifierFlags.contains(.command) == true, Format.isFolder(entry), let openInNewTab {
      openInNewTab(entry.path)
      return
    }
    open([entry.path])
  }

  @objc func openSelectionInNewTab(_ sender: Any?) {
    for folder in folders(targets(sender)) { openInNewTab?(folder) }
  }

  /// The folders Furet opens among `paths`, packages left out.
  private func folders(_ paths: [String]) -> [String] {
    (listing?.indicesOf(paths: paths) ?? []).compactMap { row(Int($0)) }.filter(Format.isFolder).map(\.path)
  }

  private func open(_ paths: [String]) {
    let entries = (listing?.indicesOf(paths: paths) ?? []).compactMap { row(Int($0)) }
    if entries.count == 1, let entry = entries.first, Format.isFolder(entry) {
      Task { await navigate(to: entry.path) }
      return
    }
    for entry in entries {
      if Format.isFolder(entry) { continue }
      NSWorkspace.shared.open(URL(fileURLWithPath: entry.path))
    }
  }

  @objc func openWith(_ sender: NSMenuItem) {
    guard let choice = sender.representedObject as? OpenWithChoice else { return }
    NSWorkspace.shared.open(
      choice.paths.map { URL(fileURLWithPath: $0) },
      withApplicationAt: choice.app,
      configuration: NSWorkspace.OpenConfiguration()
    )
  }

  /// Edits the name in place; with several items, opens the batch rename sheet (Furet Pro).
  @objc func renameSelection(_ sender: Any?) {
    let paths = targets(sender)
    if paths.count > 1 {
      beginBatchRename(paths)
    } else if paths.count == 1 {
      beginRename(paths[0])
    }
  }

  func beginBatchRename(_ paths: [String]) {
    guard let pro, pro.unlock(.batchRename), let window = view.window else { return }
    let sheet = BatchRenameController(paths: paths) { [weak self] names in
      guard let self else { return }
      Task { await self.operations.renameAll(paths, to: names) }
    }
    batchRename = sheet
    guard let sheetWindow = sheet.window else { return }
    window.beginSheet(sheetWindow) { [weak self] _ in self?.batchRename = nil }
  }

  @objc func duplicateSelection(_ sender: Any?) {
    let paths = targets(sender)
    Task { await operations.duplicate(paths) }
  }

  /// F5 and F6, with two panes: into the other pane's folder.
  @objc func copyToOtherPane(_ sender: Any?) {
    guard let target = otherPane()?.currentDirectory else { return }
    let paths = targets(sender)
    Task { await operations.copy(paths, into: target) }
  }

  @objc func moveToOtherPane(_ sender: Any?) {
    guard let target = otherPane()?.currentDirectory else { return }
    let paths = targets(sender)
    Task { await operations.move(paths, into: target) }
  }

  /// Tab, with two panes.
  func focusOtherPane() -> Bool {
    guard let other = otherPane() else { return false }
    return view.window?.makeFirstResponder(other.table) ?? false
  }

  @objc func makeAlias(_ sender: Any?) {
    guard let dir else { return }
    operations.makeAliases(targets(sender), into: dir)
  }

  /// The selected folders, or the folder shown when nothing is selected.
  @objc func addToSidebar(_ sender: Any?) {
    Favorites.add(sidebarCandidates(sender), store)
  }

  private func sidebarCandidates(_ sender: Any?) -> [String] {
    let paths = targets(sender)
    return (paths.isEmpty ? dir.map { [$0] } ?? [] : paths).filter(Favorites.canAdd)
  }

  @objc func moveToTrash(_ sender: Any?) {
    let paths = targets(sender)
    guard !paths.isEmpty else { return }
    Task { await operations.trash(paths) }
  }

  @objc func quickLook(_ sender: Any?) {
    toggleQuickLook()
  }

  @objc func revealInFinder(_ sender: Any?) {
    NSWorkspace.shared.activateFileViewerSelecting(targets(sender).map { URL(fileURLWithPath: $0) })
  }

  /// With nothing selected, the folder shown, like Finder.
  @objc func getInfo(_ sender: Any?) {
    let paths = targets(sender)
    InfoWindowController.show(paths.isEmpty ? [dir].compactMap { $0 } : paths, cascadingFrom: view.window)
  }

  @objc func compress(_ sender: Any?) {
    let paths = targets(sender)
    Task { await operations.compress(paths) }
  }

  /// The archive goes next to the items, so they must share a folder.
  private func canCompress(_ paths: [String]) -> Bool {
    Set(paths.map { ($0 as NSString).deletingLastPathComponent }).count == 1
  }

  /// The share picker, under the first item's name.
  @objc func share(_ sender: Any?) {
    let paths = targets(sender)
    guard !paths.isEmpty else { return }
    let picker = NSSharingServicePicker(items: paths.map { URL(fileURLWithPath: $0) })
    let index = listing?.indicesOf(paths: paths).first.map { Int($0) }
    let rect = index.map { table.frameOfCell(atColumn: 0, row: $0) } ?? table.visibleRect
    picker.show(relativeTo: rect, of: table, preferredEdge: .maxY)
  }

  @objc func eject(_ sender: Any?) {
    for volume in targets(sender) where Volumes.isEjectable(volume) {
      Task {
        do {
          try await Volumes.eject(volume)
        } catch {
          showError(
            String(localized: "Couldn't eject “\(FileManager.default.displayName(atPath: volume))”", bundle: .module),
            detail: error.localizedDescription
          )
        }
      }
    }
  }

  // MARK: Edit menu

  @objc func undo(_ sender: Any?) { undoManager?.undo() }
  @objc func redo(_ sender: Any?) { undoManager?.redo() }

  @objc func copy(_ sender: Any?) {
    let urls = targets(sender).map { URL(fileURLWithPath: $0) as NSURL }
    guard !urls.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects(urls)
  }

  @objc func copyPath(_ sender: Any?) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(targets(sender).joined(separator: "\n"), forType: .string)
  }

  @objc func paste(_ sender: Any?) {
    guard let dir else { return }
    let paths = Self.pastedPaths()
    Task { await operations.copy(paths, into: dir) }
  }

  /// Finder's Move Item Here (⌥⌘V): the copied items move instead.
  @objc func pasteAndMove(_ sender: Any?) {
    guard let dir else { return }
    let paths = Self.pastedPaths()
    Task { await operations.move(paths, into: dir) }
  }

  private static func pastedPaths() -> [String] {
    let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    return (urls as? [URL] ?? []).map(\.path)
  }

  // MARK: View and Go menus

  @objc func toggleHiddenFiles(_ sender: Any?) {
    toggleHiddenFiles()
  }

  /// View > Sort By: a column's first-click direction, or the current one if it is already the key.
  @objc func sortBy(_ sender: NSMenuItem) {
    guard let column = (sender.representedObject as? String).flatMap(Column.init(rawValue:)) else { return }
    let ascending = column.sortKey == sortKey ? self.ascending : column.defaultAscending
    table.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: ascending)]
  }

  @objc func useSortAsDefault(_ sender: Any?) {
    useSortAsDefault()
  }

  @objc func goBack(_ sender: Any?) { Task { await goBack() } }
  @objc func goForward(_ sender: Any?) { Task { await goForward() } }

  @objc func goToEnclosingFolder(_ sender: Any?) {
    guard let dir else { return }
    let parent = (dir as NSString).deletingLastPathComponent
    if parent != dir { Task { await navigate(to: parent) } }
  }

  /// A Go menu or sidebar item: its represented object is the folder's path.
  @objc func goToPlace(_ sender: Any?) {
    guard let path = (sender as? NSMenuItem)?.representedObject as? String else { return }
    Task { await navigate(to: path) }
  }

  @objc func goToFolder(_ sender: Any?) {
    guard let window = view.window else { return }
    let here = search?.showsResults == true ? nil : listing?.dir()
    let panel = GoToFolderController(store: store, here: here) { [weak self] destination, newTab in
      guard let self else { return }
      if newTab, let openInNewTab {
        openInNewTab(destination.folder)
      } else {
        Task { await self.navigate(to: destination.folder, select: destination.file) }
      }
    }
    panel.didClose = { [weak self, weak panel] in
      if self?.goToFolderPanel === panel { self?.goToFolderPanel = nil }
    }
    goToFolderPanel?.close()
    goToFolderPanel = panel
    panel.show(over: window)
  }

  @objc func pathClicked(_ sender: NSPathControl) {
    guard let url = sender.clickedPathItem?.url, url.path != dir else { return }
    Task { await navigate(to: url.path) }
  }

  // MARK: Validation

  func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    let menuItem = item as? NSMenuItem
    let count = (menuItem?.representedObject as? [String])?.count ?? table.numberOfSelectedRows
    switch item.action {
    case #selector(undo(_:)):
      menuItem?.title = undoStack.undoMenuItemTitle
      return undoStack.canUndo
    case #selector(redo(_:)):
      menuItem?.title = undoStack.redoMenuItemTitle
      return undoStack.canRedo
    case #selector(openSelection(_:)), #selector(duplicateSelection(_:)), #selector(makeAlias(_:)),
      #selector(moveToTrash(_:)), #selector(copy(_:)), #selector(copyPath(_:)), #selector(revealInFinder(_:)),
      #selector(quickLook(_:)):
      return count > 0
    case #selector(renameSelection(_:)):
      menuItem?.title =
        count > 1
        ? String(localized: "Rename \(count) Items…", bundle: .module) : String(localized: "Rename", bundle: .module)
      return count > 0
    case #selector(addToSidebar(_:)):
      return !sidebarCandidates(menuItem).isEmpty
    case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)):
      return count > 0 && otherPane() != nil
    case #selector(getInfo(_:)):
      return listing != nil
    case #selector(share(_:)):
      return count > 0
    case #selector(compress(_:)):
      return count > 0 && canCompress(targets(menuItem))
    case #selector(eject(_:)):
      let paths = targets(menuItem)
      return !paths.isEmpty && paths.allSatisfy(Volumes.isEjectable)
    case #selector(openSelectionInNewTab(_:)):
      let paths = (menuItem?.representedObject as? [String]) ?? selectedPaths
      return openInNewTab != nil && !paths.isEmpty && folders(paths).count == paths.count
    case #selector(paste(_:)), #selector(pasteAndMove(_:)):
      return listing != nil && search?.showsResults != true
        && NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: nil)
    case #selector(newFolder(_:)):
      // Results have no folder of their own to create in.
      return listing != nil && search?.showsResults != true
    case #selector(find(_:)), #selector(findInContents(_:)):
      return searchItem != nil
    case #selector(chooseSearchMode(_:)):
      menuItem?.state = (menuItem?.tag == 1) == (searchMode == .contents) ? .on : .off
      return true
    case #selector(goBack(_:)):
      return history.canGoBack
    case #selector(goForward(_:)):
      return history.canGoForward
    case #selector(goToEnclosingFolder(_:)):
      return dir.map { $0 != "/" } ?? false
    case #selector(sortBy(_:)):
      let column = (menuItem?.representedObject as? String).flatMap(Column.init(rawValue:))
      menuItem?.state = column?.sortKey == sortKey ? .on : .off
      return listing != nil
    case #selector(toggleColumn(_:)):
      return menuItem.map(validateColumnItem) ?? false
    case #selector(useSortAsDefault(_:)):
      return listing != nil
    case #selector(toggleHiddenFiles(_:)):
      menuItem?.state = showHidden ? .on : .off
      return true
    default:
      return true
    }
  }

  // MARK: Context menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    if menu === table.headerView?.menu {
      fillColumnsMenu(menu)
      return
    }
    let clicked = table.clickedRow
    let paths: [String]
    let rows: IndexSet
    if clicked < 0 {
      (paths, rows) = ([], [])
    } else if table.selectedRowIndexes.contains(clicked) {
      (paths, rows) = (selectedPaths, table.selectedRowIndexes)
    } else {
      (paths, rows) = (row(clicked).map { [$0.path] } ?? [], [clicked])
    }

    func add(_ title: String, _ action: Selector, key: String = "") {
      let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
      item.target = self
      item.representedObject = paths.isEmpty ? nil : paths
    }

    guard !paths.isEmpty else {
      add(String(localized: "New Folder", bundle: .module), #selector(newFolder(_:)))
      add(String(localized: "Paste", bundle: .module), #selector(paste(_:)))
      menu.addItem(.separator())
      add(String(localized: "Show Hidden Files", bundle: .module), #selector(toggleHiddenFiles(_:)))
      return
    }
    add(String(localized: "Open", bundle: .module), #selector(openSelection(_:)))
    if openInNewTab != nil && folders(paths).count == paths.count {
      add(String(localized: "Open in New Tab", bundle: .module), #selector(openSelectionInNewTab(_:)))
    }
    if let openWith = openWithMenu(paths) {
      let item = menu.addItem(
        withTitle: String(localized: "Open With", bundle: .module), action: nil, keyEquivalent: "")
      item.submenu = openWith
    }
    menu.addItem(.separator())
    add(String(localized: "Get Info", bundle: .module), #selector(getInfo(_:)))
    add(String(localized: "Quick Look", bundle: .module), #selector(quickLook(_:)))
    add(
      paths.count > 1
        ? String(localized: "Rename \(paths.count) Items…", bundle: .module)
        : String(localized: "Rename", bundle: .module),
      #selector(renameSelection(_:)))
    if canCompress(paths) { add(String(localized: "Compress", bundle: .module), #selector(compress(_:))) }
    add(String(localized: "Duplicate", bundle: .module), #selector(duplicateSelection(_:)))
    add(String(localized: "Make Alias", bundle: .module), #selector(makeAlias(_:)))
    if paths.allSatisfy(Favorites.canAdd) {
      add(String(localized: "Add to Sidebar", bundle: .module), #selector(addToSidebar(_:)))
    }
    if otherPane() != nil {
      menu.addItem(.separator())
      add(String(localized: "Copy to Other Pane", bundle: .module), #selector(copyToOtherPane(_:)))
      add(String(localized: "Move to Other Pane", bundle: .module), #selector(moveToOtherPane(_:)))
    }
    menu.addItem(.separator())
    add(String(localized: "Copy", bundle: .module), #selector(copy(_:)))
    add(String(localized: "Copy Path", bundle: .module), #selector(copyPath(_:)))
    menu.addItem(NSSharingServicePicker(items: paths.map { URL(fileURLWithPath: $0) }).standardShareMenuItem)
    add(String(localized: "Reveal in Finder", bundle: .module), #selector(revealInFinder(_:)))
    menu.addItem(.separator())
    add(String(localized: "Move to Trash", bundle: .module), #selector(moveToTrash(_:)))
    if paths.allSatisfy(Volumes.isEjectable) { add(String(localized: "Eject", bundle: .module), #selector(eject(_:))) }
    menu.addItem(.separator())
    menu.addItem(tagPalette(for: paths, rows: rows))
  }

  /// The Finder tags' colors, checked for those the items at `rows` have.
  func tagPalette(for paths: [String], rows: IndexSet) -> NSMenuItem {
    let colors = rows.map { row($0).map { Array($0.tagColors) } ?? [] }
    return Tags.paletteItem(for: colors) { [weak self] color, on in
      Task { await self?.operations.setTag(color, on: on, for: paths) }
    }
  }

  /// Apps that open the first item, its default app first.
  private func openWithMenu(_ paths: [String]) -> NSMenu? {
    guard let first = paths.first.map({ URL(fileURLWithPath: $0) }) else { return nil }
    let workspace = NSWorkspace.shared
    let preferred = workspace.urlForApplication(toOpen: first)
    var apps = workspace.urlsForApplications(toOpen: first).filter { $0 != preferred }
    apps.sort { FileManager.default.displayName(atPath: $0.path) < FileManager.default.displayName(atPath: $1.path) }
    if let preferred { apps.insert(preferred, at: 0) }
    guard !apps.isEmpty else { return nil }
    let menu = NSMenu()
    for (index, app) in apps.enumerated() {
      var title = FileManager.default.displayName(atPath: app.path)
      if index == 0 && preferred != nil { title += String(localized: " (default)", bundle: .module) }
      let item = menu.addItem(withTitle: title, action: #selector(openWith(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = OpenWithChoice(app: app, paths: paths)
      let icon = workspace.icon(forFile: app.path)
      icon.size = NSSize(width: 16, height: 16)
      item.image = icon
      if index == 0 && preferred != nil && apps.count > 1 { menu.addItem(.separator()) }
    }
    return menu
  }

  // MARK: Rename in place

  /// Edits the name cell of `path`, with the name before the extension selected, like Finder.
  func beginRename(_ path: String) {
    guard let index = listing?.indicesOf(paths: [path]).first.map({ Int($0) }) else { return }
    table.selectRowIndexes([index], byExtendingSelection: false)
    table.scrollRowToVisible(index)
    guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: true) as? NSTableCellView,
      let field = cell.textField, let entry = row(index)
    else { return }
    renaming = (path, entry.name)
    field.isEditable = true
    field.delegate = self
    view.window?.makeFirstResponder(field)
    let stem = Format.isFolder(entry) ? entry.name : (entry.name as NSString).deletingPathExtension
    field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
  }

  func controlTextDidEndEditing(_ notification: Notification) {
    guard let field = notification.object as? NSTextField, field !== searchItem?.searchField, let renaming
    else { return }
    self.renaming = nil
    field.isEditable = false
    view.window?.makeFirstResponder(table)
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != renaming.name else {
      field.stringValue = renaming.name
      return
    }
    Task {
      if await operations.rename(renaming.path, to: name) == nil { field.stringValue = renaming.name }
    }
  }

  /// Escape cancels the rename.
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if control === searchItem?.searchField { return moveFromSearchField(selector) }
    guard selector == #selector(NSResponder.cancelOperation(_:)), let renaming else { return false }
    textView.string = renaming.name
    view.window?.makeFirstResponder(table)
    return true
  }
}
