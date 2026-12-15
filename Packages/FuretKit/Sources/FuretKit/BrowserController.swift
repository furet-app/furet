import AppKit
import FuretCore
import Quartz
import os

private let log = Logger(subsystem: "app.furet", category: "browser")

enum Column: String, CaseIterable {
  case name, size, modified, kind

  var title: String {
    switch self {
    case .name: String(localized: "Name", bundle: .module)
    case .size: String(localized: "Size", bundle: .module)
    case .modified: String(localized: "Date Modified", bundle: .module)
    case .kind: String(localized: "Kind", bundle: .module)
    }
  }

  var width: CGFloat {
    switch self {
    case .name: 420
    case .size: 90
    case .modified: 170
    case .kind: 200
    }
  }

  var sortKey: SortKey {
    switch self {
    case .name: .name
    case .size: .size
    case .modified: .modified
    case .kind: .kind
    }
  }

  /// Finder's first click: names and kinds A to Z, sizes and dates largest and newest first.
  var defaultAscending: Bool { self == .name || self == .kind }
}

/// One folder in a table. The listing lives in Rust; the table pulls only the rows it shows.
final class BrowserController: NSViewController {
  let table = FileTableView()
  let scrollView = NSScrollView()
  private let pathLabel = NSTextField(labelWithString: "")
  private let statusLabel = NSTextField(labelWithString: "")

  private(set) var listing: Listing?
  private var sortKey = SortKey.name
  private var ascending = true
  private var rowCache: [Int: Row] = [:]
  private var previewPaths: [String] = []
  private let options: LaunchOptions

  init(options: LaunchOptions) {
    self.options = options
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    let back = NSButton(
      image: NSImage(
        systemSymbolName: "chevron.left",
        accessibilityDescription: String(localized: "Enclosing Folder", bundle: .module)
      )!,
      target: self,
      action: #selector(goToParent)
    )
    back.bezelStyle = .accessoryBarAction
    back.toolTip = String(localized: "Enclosing Folder", bundle: .module)
    pathLabel.lineBreakMode = .byTruncatingHead
    pathLabel.font = .systemFont(ofSize: 13, weight: .medium)
    let toolbar = NSStackView(views: [back, pathLabel])
    toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

    configureTable()
    scrollView.documentView = table
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true

    statusLabel.font = .systemFont(ofSize: 11)
    statusLabel.textColor = .secondaryLabelColor
    statusLabel.lineBreakMode = .byTruncatingTail
    statusLabel.alignment = .center
    statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let statusBar = NSStackView(views: [statusLabel])
    statusBar.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 6, right: 12)

    let stack = NSStackView(views: [toolbar, scrollView, statusBar])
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
      root.widthAnchor.constraint(greaterThanOrEqualToConstant: 600),
      root.heightAnchor.constraint(greaterThanOrEqualToConstant: 300),
    ])
    view = root
  }

  private func configureTable() {
    for column in Column.allCases {
      let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
      tableColumn.title = column.title
      tableColumn.width = column.width
      tableColumn.sortDescriptorPrototype = NSSortDescriptor(
        key: column.rawValue,
        ascending: column.defaultAscending
      )
      if column == .size { tableColumn.headerCell.alignment = .right }
      table.addTableColumn(tableColumn)
    }
    table.style = .fullWidth
    table.rowSizeStyle = .custom
    table.rowHeight = 24
    table.usesAlternatingRowBackgroundColors = true
    table.allowsMultipleSelection = true
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.sortDescriptors = [NSSortDescriptor(key: Column.name.rawValue, ascending: true)]
    table.dataSource = self
    table.delegate = self
    table.target = self
    table.doubleAction = #selector(openClicked)
    table.browser = self
    table.registerForDraggedTypes([.fileURL])
    table.setDraggingSourceOperationMask([.copy, .move, .link, .generic], forLocal: false)
    table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
    table.draggingDestinationFeedbackStyle = .regular
  }

  /// Opens the launch folder, then runs the snapshot or benchmark it asked for.
  func start() {
    Task {
      await load(options.directory)
      if let snapshot = options.snapshot { Snapshot.take(of: self, to: snapshot) }
      if let mode = options.bench { Bench(browser: self, mode: mode).start() }
    }
  }

  // MARK: Listing

  /// Reads and sorts `dir` off the main thread, then shows it; `select` is a path to select, if listed.
  func load(_ dir: String, select: String? = nil) async {
    let key = sortKey
    let ascending = ascending
    let started = ContinuousClock.now
    let result = await Task.detached {
      Result { try Listing.open(dir: dir, key: key, ascending: ascending, showHidden: false) }
    }.value
    let opened = ContinuousClock.now - started
    switch result {
    case .failure(let error):
      log.error("cannot open \(dir, privacy: .private): \(error, privacy: .public)")
      setStatus(String(localized: "Couldn't open “\((dir as NSString).lastPathComponent)”", bundle: .module))
      NSSound.beep()
    case .success(let listing):
      let shown = ContinuousClock.now
      show(listing)
      if let select, let index = listing.indicesOf(paths: [select]).first {
        table.selectRowIndexes([Int(index)], byExtendingSelection: false)
        table.scrollRowToVisible(Int(index))
      }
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
    }
  }

  private func show(_ listing: Listing) {
    self.listing = listing
    rowCache.removeAll()
    let dir = listing.dir()
    pathLabel.stringValue = dir
    view.window?.title = FileManager.default.displayName(atPath: dir)
    view.window?.representedURL = URL(fileURLWithPath: dir)
    table.reloadData()
    table.scrollRowToVisible(0)
    updateStatus()
    refreshPreview()
  }

  func row(_ index: Int) -> Row? {
    if let row = rowCache[index] { return row }
    guard let row = listing?.row(index: UInt64(index)) else { return nil }
    if rowCache.count > 4000 { rowCache.removeAll(keepingCapacity: true) }
    rowCache[index] = row
    return row
  }

  /// Sorts in Rust and keeps the selection, like Finder. Returns the core sort time and the total.
  @discardableResult
  func resort(_ key: SortKey, ascending: Bool) -> (core: Duration, total: Duration) {
    guard let listing else { return (.zero, .zero) }
    sortKey = key
    self.ascending = ascending
    let started = ContinuousClock.now
    let selected = selectedPaths
    listing.sort(key: key, ascending: ascending)
    let core = ContinuousClock.now - started
    rowCache.removeAll()
    refillRealizedRows()
    let indices = listing.indicesOf(paths: selected).map { Int($0) }
    table.selectRowIndexes(IndexSet(indices), byExtendingSelection: false)
    if let first = indices.first { table.scrollRowToVisible(first) }
    return (core, ContinuousClock.now - started)
  }

  /// Same row count after a sort: refill the row views AppKit already holds
  /// (visible and prepared ones) instead of reloadData, which rebuilds them all.
  private func refillRealizedRows() {
    table.enumerateAvailableRowViews { rowView, index in
      guard let entry = row(index) else { return }
      for (i, column) in Column.allCases.enumerated() {
        if let cell = rowView.view(atColumn: i) as? NSTableCellView { fill(cell, column, entry) }
      }
    }
  }

  var selectedPaths: [String] {
    listing?.paths(indices: table.selectedRowIndexes.map { UInt64($0) }) ?? []
  }

  // MARK: Actions

  @objc func goToParent() {
    guard let dir = listing?.dir() else { return }
    let parent = (dir as NSString).deletingLastPathComponent
    if parent != dir { Task { await load(parent, select: dir) } }
  }

  @objc private func openClicked() {
    guard table.clickedRow >= 0 else { return }
    open(rows: [table.clickedRow])
  }

  func openSelection() { open(rows: Array(table.selectedRowIndexes)) }

  private func open(rows: [Int]) {
    let entries = rows.compactMap(row)
    if entries.count == 1, let entry = entries.first, Format.isFolder(entry) {
      Task { await load(entry.path) }
      return
    }
    for entry in entries { NSWorkspace.shared.open(URL(fileURLWithPath: entry.path)) }
  }

  // MARK: Status

  private func updateStatus() {
    let total = Int(listing?.len() ?? 0)
    let selected = table.numberOfSelectedRows
    statusLabel.stringValue =
      selected > 0
      ? String(localized: "\(selected) of \(total) selected", bundle: .module)
      : String(localized: "\(total) items", bundle: .module)
  }

  /// A transient message in the status bar, until the selection changes.
  func setStatus(_ text: String) { statusLabel.stringValue = text }

  // MARK: Quick Look

  func toggleQuickLook() {
    guard let panel = QLPreviewPanel.shared() else { return }
    if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible {
      panel.orderOut(nil)
    } else {
      panel.makeKeyAndOrderFront(nil)
    }
  }

  private func refreshPreview() {
    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
      panel.dataSource === self
    else { return }
    previewPaths = selectedPaths
    panel.reloadData()
  }

  // QLPreviewPanelController is an NSObject category, so these are nonisolated;
  // AppKit only calls them on the main thread.
  nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

  nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
    let panel = panel!
    MainActor.assumeIsolated {
      previewPaths = selectedPaths
      panel.dataSource = self
      panel.delegate = self
      panel.reloadData()
    }
  }

  nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
    let panel = panel!
    MainActor.assumeIsolated {
      panel.dataSource = nil
      panel.delegate = nil
    }
  }
}

// MARK: - Table

extension BrowserController: NSTableViewDataSource, NSTableViewDelegate {
  func numberOfRows(in tableView: NSTableView) -> Int {
    Int(listing?.len() ?? 0)
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
    guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue), let entry = row(index)
    else { return nil }
    let cell =
      tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? NSTableCellView
      ?? FileCell(
        identifier: tableColumn.identifier,
        withIcon: column == .name,
        alignment: column == .size ? .right : .left
      )
    fill(cell, column, entry)
    return cell
  }

  private func fill(_ cell: NSTableCellView, _ column: Column, _ entry: Row) {
    cell.objectValue = entry.path
    switch column {
    case .name:
      cell.textField?.stringValue = entry.name
      cell.imageView?.image = Icons.shared.icon(for: entry) { [weak cell] image in
        if cell?.objectValue as? String == entry.path { cell?.imageView?.image = image }
      }
    case .size:
      cell.textField?.stringValue = entry.kind == .dir ? "--" : Format.size(entry.size)
    case .modified:
      cell.textField?.stringValue = entry.modified.map(Format.date) ?? ""
    case .kind:
      cell.textField?.stringValue = Format.kind(entry)
    }
  }

  func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
    guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
      let column = Column(rawValue: key)
    else { return }
    let (core, total) = resort(column.sortKey, ascending: descriptor.ascending)
    log.info(
      "sorted by \(key, privacy: .public): core \(Format.ms(core), privacy: .public), total \(Format.ms(total), privacy: .public)"
    )
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    updateStatus()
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

  func tableView(
    _ tableView: NSTableView,
    draggingSession session: NSDraggingSession,
    endedAt screenPoint: NSPoint,
    operation: NSDragOperation
  ) {
    // The destination (Finder) performs a move itself: the folder changed under us.
    if operation.contains(.move), let dir = listing?.dir() {
      let selected = selectedPaths.first
      Task { await load(dir, select: selected) }
    }
  }

  // MARK: Drop in

  func tableView(
    _ tableView: NSTableView,
    validateDrop info: any NSDraggingInfo,
    proposedRow index: Int,
    proposedDropOperation dropOperation: NSTableView.DropOperation
  ) -> NSDragOperation {
    let target: String
    if dropOperation == .on, let entry = row(index), Format.isFolder(entry) {
      target = entry.path
    } else {
      // Anywhere else in the list means the folder shown.
      tableView.setDropRow(-1, dropOperation: .on)
      guard let dir = listing?.dir() else { return [] }
      target = dir
    }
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
    let count = DropRules.urls(info).count
    let name = FileManager.default.displayName(atPath: target)
    // File operations land in furet-core next; until then the drop is only reported.
    setStatus(
      String(
        localized: "Not done yet: \(Format.operation(operation)) \(count) items into “\(name)”",
        bundle: .module
      )
    )
    return true
  }
}

// MARK: - Quick Look panel

extension BrowserController: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
    MainActor.assumeIsolated { previewPaths.count }
  }

  nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    MainActor.assumeIsolated { NSURL(fileURLWithPath: previewPaths[index]) }
  }

  /// Up and down in the panel move the table's selection, like Finder.
  nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
    guard event.type == .keyDown, [KeyCode.down, KeyCode.up].contains(event.keyCode) else { return false }
    nonisolated(unsafe) let event = event!
    return MainActor.assumeIsolated {
      table.keyDown(with: event)
      return true
    }
  }

  /// Zooms the panel out of the row's icon.
  nonisolated func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
    let path = item.previewItemURL?.path
    return MainActor.assumeIsolated {
      guard let path, let index = listing?.indicesOf(paths: [path]).first,
        let cell = table.view(atColumn: 0, row: Int(index), makeIfNecessary: false) as? NSTableCellView,
        let icon = cell.imageView, let window = table.window
      else { return .zero }
      return window.convertToScreen(icon.convert(icon.bounds, to: nil))
    }
  }
}
