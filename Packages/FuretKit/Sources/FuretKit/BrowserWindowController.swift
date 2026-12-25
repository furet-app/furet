import AppKit
import FuretCore

extension NSToolbarItem.Identifier {
  static let back = NSToolbarItem.Identifier("back")
  static let forward = NSToolbarItem.Identifier("forward")
  static let search = NSToolbarItem.Identifier("search")
}

/// A browser window, or one tab of a window: the sidebar and one folder, or two side by side
/// (Furet Pro), with back, forward and search in the toolbar.
final class BrowserWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate,
  NSMenuItemValidation
{
  /// The pane in use: the toolbar, the sidebar and the title follow it.
  private(set) var browser: BrowserController
  /// Left to right.
  private(set) var panes: [BrowserController]
  let sidebar: SidebarController
  let preview = PreviewController()
  private let paneSplit = NSSplitViewController()
  private var previewItem: NSSplitViewItem!
  private var searchToolbarItem: NSSearchToolbarItem?
  private weak var app: AppController?

  /// The folder shown in the pane in use, or the one being opened.
  var directory: String { browser.currentDirectory }

  /// What the session remembers of this tab.
  var sessionTab: SessionTab {
    SessionTab(path: panes[0].currentDirectory, second: panes.count > 1 ? panes[1].currentDirectory : nil)
  }

  init(app: AppController, directory: String, second: String? = nil, launchTasks: Bool = false) {
    self.app = app
    browser = BrowserController(options: app.options, store: app.store, pro: app.pro)
    panes = [browser]
    sidebar = SidebarController(store: app.store)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    super.init(window: window)

    let split = BrowserSplitViewController()
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    sidebarItem.minimumThickness = 150
    sidebarItem.maximumThickness = 300
    split.addSplitViewItem(sidebarItem)
    paneSplit.splitView.isVertical = true
    paneSplit.splitView.dividerStyle = .thin
    paneSplit.addSplitViewItem(NSSplitViewItem(viewController: browser))
    split.addSplitViewItem(NSSplitViewItem(viewController: paneSplit))
    previewItem = NSSplitViewItem(inspectorWithViewController: preview)
    previewItem.minimumThickness = 260
    previewItem.maximumThickness = 600
    previewItem.canCollapse = true
    split.addSplitViewItem(previewItem)
    split.splitView.autosaveName = "Browser"
    window.contentViewController = split
    let shows = (try? app.store.showsPreview()) ?? false
    previewItem.isCollapsed = !shows
    split.showsPreview = shows
    split.togglePreview = { [weak self] in self?.togglePreview(nil) }

    let toolbar = NSToolbar(identifier: "Browser")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    window.toolbar = toolbar
    window.toolbarStyle = .unified
    window.setContentSize(NSSize(width: 1100, height: 700))
    window.tabbingIdentifier = "Browser"
    // Furet saves its windows itself (AppController), also when Xcode kills it.
    window.isRestorable = false
    window.isReleasedWhenClosed = false
    window.delegate = self

    sidebar.didSelect = { [weak self] path in
      guard let browser = self?.browser else { return }
      Task { await browser.navigate(to: path) }
    }
    sidebar.drop = { [weak self] paths, folder, operation in
      self?.browser.drop(paths, into: folder, operation: operation)
    }
    sidebar.didSelectTag = { [weak self] name in
      guard let browser = self?.browser else { return }
      Task { await browser.searchTag(name) }
    }
    sidebar.tag = { [weak self] paths, color in
      guard let browser = self?.browser else { return }
      Task { await browser.operations.setTag(color, on: true, for: paths) }
    }
    configure(browser)
    browser.start(at: directory, launchTasks: launchTasks)
    if let second, app.pro.unlocked { addPane(at: second) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(proDidChange), name: ProController.didChange, object: app.pro)
  }

  private func configure(_ pane: BrowserController) {
    pane.didNavigate = { [weak self, weak pane] path in
      guard let self else { return }
      if pane === self.browser {
        self.follow(path)
        self.updatePreview()
      }
      self.app?.scheduleSave()
    }
    pane.openInNewTab = { [weak self] path in
      guard let self else { return }
      self.app?.openTab(at: path, nextTo: self)
    }
    pane.didBecomeActive = { [weak self, weak pane] in
      if let pane { self?.activate(pane) }
    }
    pane.otherPane = { [weak self, weak pane] in
      self?.panes.first { $0 !== pane }
    }
    pane.selectionDidChange = { [weak self, weak pane] in
      if pane === self?.browser { self?.updatePreview() }
    }
    pane.searchDidChange = { [weak self, weak pane] in
      if pane === self?.browser { self?.highlightInSidebar() }
    }
    pane.didReload = { [weak self, weak pane] in
      if pane === self?.browser, self?.showsPreview == true { self?.preview.refresh() }
    }
  }

  // MARK: Preview

  var showsPreview: Bool { !previewItem.isCollapsed }

  /// View > Show Preview: the selection of the pane in use, at the side. New windows show it
  /// or not as the last one toggled.
  @objc func togglePreview(_ sender: Any?) {
    let shows = !showsPreview
    previewItem.animator().isCollapsed = !shows
    do {
      try app?.store.setShowsPreview(shows: shows)
    } catch {
      log.error("cannot save the preview setting: \(FileOperations.message(error), privacy: .public)")
    }
    updatePreview()
  }

  private func updatePreview() {
    guard showsPreview else { return }
    preview.show(browser.selectedPaths, in: browser.currentDirectory)
  }

  /// The sidebar, the search field, the toolbar and the title follow the pane in use.
  private func follow(_ path: String) {
    highlightInSidebar()
    browser.updateSearchField()
    window?.representedURL = URL(fileURLWithPath: path)
    window?.toolbar?.validateVisibleItems()
  }

  /// The tag the pane searches the Mac for, or else the folder it shows: in the sidebar and the
  /// title, like Finder.
  private func highlightInSidebar() {
    let query = browser.search.map { TagQuery($0.query) }
    if browser.search?.scope == "/", browser.searchMode == .names, let query, query.tags.count == 1, query.text.isEmpty
    {
      sidebar.highlight(tag: query.tags[0])
      window?.title = query.tags[0]
    } else {
      sidebar.highlight(browser.currentDirectory)
      window?.title = FileManager.default.displayName(atPath: browser.currentDirectory)
    }
  }

  private func activate(_ pane: BrowserController) {
    guard pane !== browser, panes.contains(where: { $0 === pane }) else { return }
    browser.isActive = false
    browser.searchItem = nil
    browser = pane
    pane.isActive = true
    if let item = searchToolbarItem {
      wire(item)
      item.searchField.stringValue = pane.search?.query ?? ""
    }
    follow(pane.currentDirectory)
    updatePreview()
  }

  // MARK: Two panes

  /// View > Show Two Panes: the second pane opens on the same folder. While Furet Pro is
  /// locked, the Furet Pro window opens instead.
  @objc func toggleTwoPanes(_ sender: Any?) {
    if panes.count > 1 {
      closeOtherPane()
    } else if app?.pro.unlock(.twoPanes) == true {
      addPane(at: directory)
    }
  }

  private func addPane(at dir: String) {
    guard let app, panes.count == 1 else { return }
    let pane = BrowserController(options: app.options, store: app.store, pro: app.pro)
    pane.isActive = false
    configure(pane)
    panes.append(pane)
    paneSplit.addSplitViewItem(NSSplitViewItem(viewController: pane))
    paneSplit.splitView.layoutSubtreeIfNeeded()
    paneSplit.splitView.setPosition(paneSplit.splitView.bounds.width / 2, ofDividerAt: 0)
    pane.start(at: dir)
    app.scheduleSave()
  }

  /// Keeps the pane in use.
  private func closeOtherPane() {
    guard let other = panes.first(where: { $0 !== browser }) else { return }
    other.endSearch()
    other.goToFolderPanel?.close()
    if let item = paneSplit.splitViewItems.first(where: { $0.viewController === other }) {
      paneSplit.removeSplitViewItem(item)
    }
    panes = [browser]
    app?.scheduleSave()
  }

  /// A trial over or a license gone: back to one pane.
  @objc private func proDidChange() {
    if app?.pro.unlocked == false { closeOtherPane() }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(toggleTwoPanes(_:)) { menuItem.state = panes.count > 1 ? .on : .off }
    if menuItem.action == #selector(togglePreview(_:)) { menuItem.state = showsPreview ? .on : .off }
    return true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    window?.makeFirstResponder(browser.table)
  }

  /// Browser actions also work while the sidebar has focus.
  override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
    browser.responds(to: action) ? browser : super.supplementalTarget(forAction: action, sender: sender)
  }

  /// File > New Tab and the tab bar's + button: the same folder, in a tab after this one.
  @objc override func newWindowForTab(_ sender: Any?) {
    app?.openTab(at: directory, nextTo: self)
  }

  // MARK: Window

  func windowWillClose(_ notification: Notification) {
    for pane in panes { pane.goToFolderPanel?.close() }
    app?.windowWillClose(self)
  }

  func windowDidBecomeKey(_ notification: Notification) { app?.scheduleSave() }
  func windowDidMove(_ notification: Notification) { app?.scheduleSave() }
  func windowDidEndLiveResize(_ notification: Notification) { app?.scheduleSave() }

  /// Zoom and tiling resize without a live resize.
  func windowDidResize(_ notification: Notification) {
    if window?.inLiveResize == false { app?.scheduleSave() }
  }

  // MARK: Toolbar

  /// Searches the shown folder and everything under it as you type.
  private func searchItem() -> NSSearchToolbarItem {
    let item = NSSearchToolbarItem(itemIdentifier: .search)
    let field = item.searchField
    field.setAccessibilityIdentifier("search")
    field.sendsSearchStringImmediately = true
    field.action = #selector(BrowserController.searchFieldChanged(_:))
    searchToolbarItem = item
    wire(item)
    return item
  }

  /// The search field searches the pane in use.
  private func wire(_ item: NSSearchToolbarItem) {
    item.searchField.delegate = browser
    item.searchField.target = browser
    item.searchField.searchMenuTemplate = browser.searchMenu()
    browser.searchItem = item
    browser.updateSearchField()
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [
      .toggleSidebar, .sidebarTrackingSeparator, .back, .forward, .flexibleSpace, .search, .inspectorTrackingSeparator,
      .toggleInspector,
    ]
  }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar) + [.flexibleSpace, .space]
  }

  func toolbar(
    _ toolbar: NSToolbar,
    itemForItemIdentifier identifier: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    if identifier == .search { return searchItem() }
    let (label, symbol, action): (String, String, Selector)
    switch identifier {
    case .back:
      (label, symbol, action) = (
        String(localized: "Back", bundle: .module), "chevron.left", #selector(BrowserController.goBack(_:))
      )
    case .forward:
      (label, symbol, action) = (
        String(localized: "Forward", bundle: .module), "chevron.right", #selector(BrowserController.goForward(_:))
      )
    default:
      return nil
    }
    let item = NSToolbarItem(itemIdentifier: identifier)
    item.label = label
    item.toolTip = label
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    item.action = action
    item.isBordered = true
    item.isNavigational = true
    return item
  }
}

/// The window's sidebar, panes and preview. It restores the widths it saved when it first shows,
/// the preview's state too, which the setting for new windows overrides.
private final class BrowserSplitViewController: NSSplitViewController {
  var showsPreview: Bool?
  /// The toolbar's inspector button toggles the preview as View > Show Preview does.
  var togglePreview: (() -> Void)?

  override func toggleInspector(_ sender: Any?) {
    togglePreview?()
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    guard let showsPreview else { return }
    self.showsPreview = nil
    splitViewItems.last?.isCollapsed = !showsPreview
  }
}
