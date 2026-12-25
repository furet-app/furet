import AppKit
import FuretCore
import os

let log = Logger(subsystem: "app.furet", category: "browser")

enum Column: String, CaseIterable {
  /// `folder` only shows in search results: where each item is, under the searched folder.
  /// The order is the table's, which refilling rows relies on.
  case name, folder, size, modified, added, kind

  var title: String {
    switch self {
    case .name: String(localized: "Name", bundle: .module)
    case .size: String(localized: "Size", bundle: .module)
    case .modified: String(localized: "Date Modified", bundle: .module)
    case .added: String(localized: "Date Added", bundle: .module)
    case .kind: String(localized: "Kind", bundle: .module)
    case .folder: String(localized: "Folder", bundle: .module)
    }
  }

  /// Below it the list scrolls sideways instead: a column never shrinks out of sight.
  var minWidth: CGFloat {
    switch self {
    case .name, .folder: 150
    case .size: 60
    case .modified, .added: 120
    case .kind: 100
    }
  }

  var width: CGFloat {
    switch self {
    case .name: 380
    case .size: 90
    case .modified, .added: 150
    case .kind: 180
    case .folder: 260
    }
  }

  var sortKey: SortKey? {
    switch self {
    case .name: .name
    case .size: .size
    case .modified: .modified
    case .added: .added
    case .kind: .kind
    case .folder: nil
    }
  }

  /// Finder's first click: names and kinds A to Z, sizes and dates largest and newest first.
  var defaultAscending: Bool { self == .name || self == .kind }

  /// The columns the header's menu shows or hides.
  static let optional: [Column] = [.modified, .added, .size, .kind]
}

/// One folder in a table. The listing lives in Rust; the table pulls only the rows it shows.
final class BrowserController: NSViewController {
  let table = FileTableView()
  let scrollView = NSScrollView()
  let pathControl = NSPathControl()
  let statusLabel = NSTextField(labelWithString: "")
  let transferStatus = TransferStatus()

  private(set) var listing: Listing?
  private(set) var sortKey = SortKey.name
  private(set) var ascending = true
  private(set) var showHidden = false
  private(set) var history = History()
  private var rowCache: [Int: Row] = [:]
  private var available: Int64?
  private(set) var watcher: FolderWatcher?
  private var sortGeneration = 0
  private var reloading = false
  private var reloadAgain = false
  private var pendingSelection: [String]?
  private var settledWaiters: [CheckedContinuation<Void, Never>] = []
  var previewPaths: [String] = []
  /// The row being renamed in place, and its name before editing.
  /// Reloads wait while it is set: a reload would take the field being edited away.
  var renaming: (path: String, name: String)? {
    didSet {
      if renaming == nil && reloadDeferred {
        reloadDeferred = false
        requestReload()
      }
    }
  }
  private var reloadDeferred = false
  let options: LaunchOptions
  let store: Store
  let pro: ProController?
  /// Folder sizes, measured while Furet Pro's setting is on.
  var sizes: FolderSizes?
  var sizesPoll: Task<Void, Never>?
  /// Set while the header shows a folder's sort, which must not sort it again.
  var showingSort = false
  /// The search under the shown folder, while the search field is in use.
  var search: SearchSession?
  /// What the search field looks for: names, or the text inside files (Furet Pro).
  var searchMode = SearchMode.names
  /// The toolbar's search field, which ⌘F focuses.
  weak var searchItem: NSSearchToolbarItem?

  let undoStack = UndoManager()
  override var undoManager: UndoManager? { undoStack }
  private(set) lazy var operations: FileOperations = {
    let operations = FileOperations(undoManager: undoStack)
    operations.didChange = { [weak self] select in self?.requestReload(select: select) }
    operations.didFail = { [weak self] message in self?.showError(message) }
    operations.jobsDidChange = { [weak self] in self?.transferStatus.jobsDidChange() }
    operations.resolve = { [weak self] clash, remaining, moving in
      await self?.ask(about: clash, remaining: remaining, moving: moving)
    }
    return operations
  }()

  /// Follows every folder change: the window title, the sidebar and the toolbar.
  var didNavigate: ((String) -> Void)?
  /// The search's query changed, or the search ended: the sidebar shows the tag searched for.
  var searchDidChange: (() -> Void)?
  /// Opens a folder in a new tab of this window.
  var openInNewTab: ((String) -> Void)?
  /// Go to Folder, while it shows.
  var goToFolderPanel: GoToFolderController?
  /// Rename's sheet for several items, while it shows.
  var batchRename: BatchRenameController?
  /// The pane the window's title, toolbar and sidebar follow: the one of two panes in use.
  /// The other one's path bar fades.
  var isActive = true {
    didSet { bottomBar.alphaValue = isActive ? 1 : 0.5 }
  }
  private let bottomBar = NSStackView()
  /// The selection or the folder shown changed: the window's preview follows.
  var selectionDidChange: (() -> Void)?
  /// The folder shown changed on disk.
  var didReload: (() -> Void)?
  /// The table got focus: this pane is the one in use now.
  var didBecomeActive: (() -> Void)?
  /// The other of two panes.
  var otherPane: () -> BrowserController? = { nil }
  private(set) var startDirectory = ""
  /// The folder shown, or the one being opened.
  var currentDirectory: String { history.current ?? startDirectory }

  init(options: LaunchOptions, store: Store, pro: ProController? = nil) {
    self.options = options
    self.store = store
    self.pro = pro
    super.init(nibName: nil, bundle: nil)
    if measuresFolders { sizes = FolderSizes() }
    for name in [ProController.didChange, Self.folderSizesDidChange] {
      NotificationCenter.default.addObserver(self, selector: #selector(updateFolderSizes), name: name, object: nil)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(leaveLockedSearch), name: ProController.didChange, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(updateColumns), name: Self.columnsDidChange, object: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    configureTable()
    scrollView.documentView = table
    scrollView.hasVerticalScroller = true
    // Narrow panes scroll to the columns they can't show.
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = true

    pathControl.setAccessibilityIdentifier("path")
    statusLabel.setAccessibilityIdentifier("status")
    pathControl.pathStyle = .standard
    pathControl.controlSize = .small
    pathControl.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    pathControl.target = self
    pathControl.action = #selector(pathClicked)
    pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.lineBreakMode = .byTruncatingTail
    statusLabel.setContentHuggingPriority(.required, for: .horizontal)
    transferStatus.jobs = { [weak self] in self?.operations.jobs ?? [] }
    transferStatus.stop = { [weak self] in self?.operations.cancelJobs() }
    transferStatus.didShow = { [weak self] shown in self?.statusLabel.isHidden = shown }
    bottomBar.setViews([pathControl, statusLabel, transferStatus], in: .leading)
    bottomBar.alphaValue = isActive ? 1 : 0.5
    bottomBar.edgeInsets = NSEdgeInsets(top: 3, left: 8, bottom: 4, right: 12)
    bottomBar.spacing = 12

    let stack = NSStackView(views: [scrollView, bottomBar])
    stack.orientation = .vertical
    stack.spacing = 0
    stack.alignment = .leading
    for view in stack.arrangedSubviews {
      view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    stack.translatesAutoresizingMaskIntoConstraints = false
    let root = NSView()
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      stack.topAnchor.constraint(equalTo: root.topAnchor),
      stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      root.widthAnchor.constraint(greaterThanOrEqualToConstant: 500),
      root.heightAnchor.constraint(greaterThanOrEqualToConstant: 300),
    ])
    view = root
  }

  private func configureTable() {
    for column in Column.allCases {
      let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
      tableColumn.title = column.title
      tableColumn.minWidth = column.minWidth
      tableColumn.width = column.width
      if column.sortKey != nil {
        tableColumn.sortDescriptorPrototype = NSSortDescriptor(
          key: column.rawValue,
          ascending: column.defaultAscending
        )
      }
      tableColumn.isHidden = column == .folder || hiddenColumns.contains(column)
      if column == .size { tableColumn.headerCell.alignment = .right }
      table.addTableColumn(tableColumn)
    }
    table.setAccessibilityIdentifier("files")
    table.style = .fullWidth
    table.rowSizeStyle = .custom
    table.rowHeight = 24
    table.usesAlternatingRowBackgroundColors = true
    table.allowsMultipleSelection = true
    table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    table.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: true)]
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked)
    table.browser = self
    table.menu = NSMenu()
    table.menu?.delegate = self
    table.headerView?.menu = NSMenu()
    table.headerView?.menu?.delegate = self
    table.registerForDraggedTypes([.fileURL])
    table.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
    table.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: true)
    table.draggingDestinationFeedbackStyle = .regular
  }

  /// Opens `dir`; the launch window then runs the search, snapshot or benchmark asked for.
  func start(at dir: String, launchTasks: Bool = false) {
    startDirectory = dir
    Task {
      await navigate(to: dir)
      guard launchTasks else { return }
      if let query = options.search { await Bench.search(self, query, timed: options.bench != nil) }
      if let snapshot = options.snapshot { Snapshot.take(of: self, to: snapshot) }
      if let mode = options.bench { Bench(browser: self, mode: mode).start() }
    }
  }

  // MARK: Navigation

  /// Opens `dir` as a new step in the history.
  func navigate(to dir: String, select: String? = nil) async {
    endSearch()
    guard await load(dir, select: select), let shown = listing?.dir() else { return }
    history.visit(shown)
    recordVisit(shown)
    didNavigate?(shown)
  }

  /// Go to Folder ranks folders by how often and how recently they were opened from here.
  private func recordVisit(_ dir: String) {
    do {
      try store.recordVisit(dir: dir)
    } catch {
      log.error("cannot record a visit: \(FileOperations.message(error), privacy: .public)")
    }
  }

  func goBack() async {
    guard let target = history.back.last else { return }
    endSearch()
    guard await load(target) else { return }
    history.goBack()
    didNavigate?(target)
  }

  func goForward() async {
    guard let target = history.forward.last else { return }
    endSearch()
    guard await load(target) else { return }
    history.goForward()
    didNavigate?(target)
  }

  /// Reads and sorts `dir` off the main thread, then shows it and watches it. Selects `select`,
  /// or else the folder we came from when it is listed (going up or back).
  @discardableResult
  func load(_ dir: String, select: String? = nil) async -> Bool {
    let dir = (dir as NSString).standardizingPath
    let previous = listing?.dir()
    let (store, showHidden, sizes) = (store, self.showHidden, self.sizes)
    let started = ContinuousClock.now
    let result = await Task.detached {
      Result {
        let sort = (try? store.folderSort(dir: dir)) ?? FolderSort(key: .name, ascending: true)
        let listing = try Listing.open(dir: dir, key: sort.key, ascending: sort.ascending, showHidden: showHidden)
          .withSizes(sizes: sizes, key: sort.key, ascending: sort.ascending)
        return (listing, sort, Self.availableCapacity(dir))
      }
    }.value
    let opened = ContinuousClock.now - started
    switch result {
    case .failure(let error):
      log.error("cannot open \(dir, privacy: .private): \(FileOperations.message(error), privacy: .public)")
      showError(
        String(localized: "Couldn't open “\(FileManager.default.displayName(atPath: dir))”", bundle: .module),
        detail: FileOperations.message(error)
      )
      return false
    case .success(let (listing, sort, available)):
      let shown = ContinuousClock.now
      sortGeneration += 1
      self.available = available
      showSort(sort)
      show(listing)
      if let index = listing.indicesOf(paths: [select ?? previous].compactMap { $0 }).first {
        table.selectRowIndexes([Int(index)], byExtendingSelection: false)
        table.scrollRowToVisible(Int(index))
      }
      watch(dir)
      watcher?.inside = []
      view.layoutSubtreeIfNeeded()
      let display = ContinuousClock.now - shown
      log.info(
        "opened \(listing.len()) entries: read + sort \(Format.ms(opened), privacy: .public), show \(Format.ms(display), privacy: .public)"
      )
      if options.bench != nil {
        print(
          "BENCH open: read + sort \(Format.ms(opened)), reload + layout \(Format.ms(display)), \(listing.len()) entries"
        )
      }
      return true
    }
  }

  /// Puts the folder's sort in the header without sorting again.
  func showSort(_ sort: FolderSort) {
    sortKey = sort.key
    ascending = sort.ascending
    updateColumns()
    guard let column = Column.allCases.first(where: { $0.sortKey == sort.key }) else { return }
    showingSort = true
    table.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: sort.ascending)]
    showingSort = false
  }

  /// A header click: sorts unless the header is only showing the folder's sort.
  func headerSortChanged(_ key: SortKey, ascending: Bool) {
    guard !showingSort else { return }
    Task {
      let (core, total) = await resort(key, ascending: ascending)
      log.info(
        "sorted by \(String(describing: key), privacy: .public): core \(Format.ms(core), privacy: .public), total \(Format.ms(total), privacy: .public)"
      )
    }
  }

  private func show(_ listing: Listing) {
    self.listing = listing
    rowCache.removeAll()
    let dir = listing.dir()
    if isActive {
      view.window?.title = FileManager.default.displayName(atPath: dir)
      view.window?.representedURL = URL(fileURLWithPath: dir)
    }
    pathControl.url = URL(fileURLWithPath: dir)
    table.reloadData()
    table.scrollRowToVisible(0)
    updateStatus()
    refreshPreview()
    measureShownFolders()
  }

  func watch(_ dir: String) {
    guard watcher?.path != (dir as NSString).standardizingPath else { return }
    watcher = FolderWatcher(path: dir) { [weak self] change in
      switch change {
      case .content: self?.requestReload()
      case .folder: self?.folderVanishedOrMoved()
      }
    }
    watcher?.changes = { [weak self] paths in self?.foldersChanged(paths) }
  }

  /// The shown folder was moved or deleted: fall back to its nearest existing ancestor.
  private func folderVanishedOrMoved() {
    guard var dir = listing?.dir() else { return }
    if FileManager.default.fileExists(atPath: dir) {
      requestReload()
      return
    }
    while !FileManager.default.fileExists(atPath: dir) && dir != "/" {
      dir = (dir as NSString).deletingLastPathComponent
    }
    Task { await navigate(to: dir) }
  }

  // MARK: Rows

  func row(_ index: Int) -> Row? {
    if let row = rowCache[index] { return row }
    guard let row = listing?.row(index: UInt64(index)) else { return nil }
    if rowCache.count > 4000 { rowCache.removeAll(keepingCapacity: true) }
    rowCache[index] = row
    return row
  }

  var selectedPaths: [String] {
    listing?.paths(indices: table.selectedRowIndexes.map { UInt64($0) }) ?? []
  }

  /// Sorts off the main thread and keeps the selection, like Finder. The last request wins.
  /// Returns the core sort time and the total.
  @discardableResult
  func resort(_ key: SortKey, ascending: Bool, remembering: Bool = true) async -> (core: Duration, total: Duration) {
    guard let current = listing else { return (.zero, .zero) }
    sortKey = key
    self.ascending = ascending
    updateColumns()
    let showsResults = search?.showsResults == true
    if showsResults {
      search?.sort = FolderSort(key: key, ascending: ascending)
    } else if remembering {
      remember(FolderSort(key: key, ascending: ascending), for: current.dir())
    }
    sortGeneration += 1
    let generation = sortGeneration
    let started = ContinuousClock.now
    let sorted = await Task.detached { current.sorted(key: key, ascending: ascending) }.value
    let core = ContinuousClock.now - started
    guard generation == sortGeneration, showsResults == (search?.showsResults == true) else { return (core, core) }
    guard listing === current else {
      // A reload or fresher results landed meanwhile: sort those.
      return await resort(key, ascending: ascending, remembering: false)
    }
    replace(with: sorted, select: selectedPaths, keepRowViews: true)
    if let first = table.selectedRowIndexes.first { table.scrollRowToVisible(first) }
    return (core, ContinuousClock.now - started)
  }

  /// SQLite in WAL mode: a write takes tens of microseconds, fine on the main thread.
  private func remember(_ sort: FolderSort, for dir: String) {
    do {
      try store.setFolderSort(dir: dir, sort: sort)
    } catch {
      log.error(
        "cannot remember the sort of \(dir, privacy: .private): \(FileOperations.message(error), privacy: .public)")
    }
  }

  /// The shown sort becomes the one of every folder that has none of its own.
  func useSortAsDefault() {
    do {
      try store.setDefaultSort(sort: FolderSort(key: sortKey, ascending: ascending))
    } catch {
      showError(FileOperations.message(error))
    }
  }

  /// Reads the folder again after a change on disk, keeping the selection and scroll position;
  /// `select` replaces the selection (what an operation just created). Requests coalesce.
  func requestReload(select: [String]? = nil) {
    if let select { pendingSelection = select }
    if renaming != nil {
      reloadDeferred = true
      return
    }
    if reloading {
      reloadAgain = true
      return
    }
    reloading = true
    Task {
      repeat {
        reloadAgain = false
        let select = pendingSelection
        pendingSelection = nil
        await reload(select: select)
      } while reloadAgain
      reloading = false
      for waiter in settledWaiters { waiter.resume() }
      settledWaiters.removeAll()
    }
  }

  /// Returns once pending reloads are done, so what an operation created is in the table.
  func settled() async {
    guard reloading else { return }
    await withCheckedContinuation { settledWaiters.append($0) }
  }

  private func reload(select: [String]?) async {
    if search?.showsResults == true {
      await refreshResults(select: select)
      return
    }
    guard let current = listing else { return }
    let dir = current.dir()
    let (key, ascending, showHidden, sizes) = (sortKey, self.ascending, self.showHidden, self.sizes)
    let expanded = current.expandedPaths()
    let result = await Task.detached {
      let fresh = try? Listing.open(dir: dir, key: key, ascending: ascending, showHidden: showHidden)
        .withSizes(sizes: sizes, key: key, ascending: ascending)
      let shown =
        expanded.isEmpty ? fresh : fresh?.expanded(paths: expanded, recursive: false, key: key, ascending: ascending)
      return (shown, Self.availableCapacity(dir))
    }.value
    guard listing === current, sortKey == key, self.ascending == ascending else {
      // Sorted or expanded meanwhile: read the folder again, if it still shows.
      if listing?.dir() == dir {
        pendingSelection = pendingSelection ?? select
        reloadAgain = true
      }
      return
    }
    guard let fresh = result.0 else { return }
    available = result.1
    let origin = scrollView.contentView.bounds.origin
    replace(with: fresh, select: select ?? selectedPaths, keepRowViews: false)
    didReload?()
    watcher?.inside = Set(fresh.expandedPaths())
    if let select, !select.isEmpty, let first = table.selectedRowIndexes.first {
      table.scrollRowToVisible(first)
    } else {
      scrollView.contentView.scroll(to: origin)
      scrollView.reflectScrolledClipView(scrollView.contentView)
    }
  }

  /// `keepRowViews` refills the row views AppKit holds instead of rebuilding them all with
  /// reloadData, which costs ~15 ms: for a sort, or results that change as you type.
  func replace(with listing: Listing, select: [String], keepRowViews: Bool) {
    self.listing = listing
    rowCache.removeAll()
    if keepRowViews {
      if table.numberOfRows != Int(listing.len()) {
        // Without this, new rows fade in, and stay transparent while the window is not displayed.
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.noteNumberOfRowsChanged()
        }
      }
      refillRealizedRows()
    } else {
      table.reloadData()
    }
    let indices = listing.indicesOf(paths: select).map { Int($0) }
    table.selectRowIndexes(IndexSet(indices), byExtendingSelection: false)
    updateStatus()
    refreshPreview()
    measureShownFolders()
  }

  /// Refills the row views AppKit holds, visible and prepared ones.
  func refillRealizedRows() {
    rowCache.removeAll()
    table.enumerateAvailableRowViews { rowView, index in
      guard let entry = row(index) else { return }
      for (i, column) in Column.allCases.enumerated() {
        if let cell = rowView.view(atColumn: i) as? NSTableCellView { fill(cell, column, entry) }
      }
    }
  }

  func fill(_ cell: NSTableCellView, _ column: Column, _ entry: Row) {
    cell.objectValue = entry.path
    switch column {
    case .name:
      let folder = Format.isFolder(entry)
      let outline = search?.showsResults != true
      (cell as? FileCell)?.showOutline(
        depth: Int(entry.depth),
        expanded: outline && folder ? entry.expanded : nil,
        reservesDisclosure: outline
      )
      cell.textField?.stringValue = entry.name
      (cell as? FileCell)?.showTags(entry.tagColors)
      cell.imageView?.image = Icons.shared.icon(for: entry) { [weak cell] image in
        if cell?.objectValue as? String == entry.path { cell?.imageView?.image = image }
      }
    case .size:
      cell.textField?.stringValue = sizeText(entry)
    case .modified:
      cell.textField?.stringValue = entry.modified.map(Format.date) ?? ""
    case .added:
      cell.textField?.stringValue = entry.added.map(Format.date) ?? ""
    case .kind:
      cell.textField?.stringValue = Format.kind(entry)
    case .folder:
      cell.textField?.stringValue = search.map { Format.folder(of: entry.path, under: $0.scope) } ?? ""
    }
  }

  func toggleHiddenFiles() {
    showHidden.toggle()
    requestReload()
  }

  // MARK: Status

  func updateStatus() {
    if let search, search.showsResults {
      statusLabel.stringValue = search.status(selected: table.numberOfSelectedRows)
      return
    }
    let total = Int(listing?.rootLen() ?? 0)
    let selected = table.numberOfSelectedRows
    var text =
      selected > 0
      ? String(localized: "\(selected) of \(total) selected", bundle: .module)
      : String(localized: "\(total) items", bundle: .module)
    if let available {
      text += String(localized: ", \(Format.size(UInt64(max(0, available)))) available", bundle: .module)
    }
    statusLabel.stringValue = text
  }

  func showError(_ message: String, detail: String? = nil) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText =
      detail == nil ? String(localized: "The operation couldn't be completed.", bundle: .module) : message
    alert.informativeText = detail ?? message
    if let window = view.window {
      alert.beginSheetModal(for: window)
    } else {
      log.error("\(alert.messageText, privacy: .public) \(alert.informativeText, privacy: .public)")
    }
  }

  /// Finder's prompt for an item that lands on a taken name. The replaced item goes to the Trash.
  func ask(about clash: Clash, remaining: Int, moving: Bool) async -> ClashAnswer? {
    guard let window = view.window else { return ClashAnswer(choice: .keepBoth, applyToAll: true) }
    let alert = NSAlert()
    let name = (clash.existing as NSString).lastPathComponent
    alert.messageText = String(localized: "An item named “\(name)” already exists in this location.", bundle: .module)
    alert.informativeText =
      moving
      ? String(
        localized: "Do you want to replace it with the one you’re moving? It goes to the Trash.", bundle: .module)
      : String(
        localized: "Do you want to replace it with the one you’re copying? It goes to the Trash.", bundle: .module)
    alert.icon = NSWorkspace.shared.icon(forFile: clash.source)
    alert.addButton(withTitle: String(localized: "Replace", bundle: .module))
    alert.addButton(withTitle: String(localized: "Stop", bundle: .module)).keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: String(localized: "Keep Both", bundle: .module))
    if remaining > 1 {
      alert.showsSuppressionButton = true
      alert.suppressionButton?.title = String(localized: "Apply to All", bundle: .module)
    }
    let response = await alert.beginSheetModal(for: window)
    let applyToAll = alert.suppressionButton?.state == .on
    switch response {
    case .alertFirstButtonReturn: return ClashAnswer(choice: .replace, applyToAll: applyToAll)
    case .alertThirdButtonReturn: return ClashAnswer(choice: .keepBoth, applyToAll: applyToAll)
    default: return nil
    }
  }

  /// What Finder shows: the space for important use, purgeable files counted. Other volumes than
  /// the startup disk report 0 for it, so they show the plain free space.
  nonisolated private static func availableCapacity(_ dir: String) -> Int64? {
    let values = try? URL(fileURLWithPath: dir).resourceValues(forKeys: [
      .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
    ])
    if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
    return values?.volumeAvailableCapacity.map(Int64.init)
  }
}
