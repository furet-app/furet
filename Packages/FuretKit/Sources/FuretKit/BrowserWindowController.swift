import AppKit

extension NSToolbarItem.Identifier {
  static let back = NSToolbarItem.Identifier("back")
  static let forward = NSToolbarItem.Identifier("forward")
  static let search = NSToolbarItem.Identifier("search")
}

/// A browser window, or one tab of a window: the sidebar and one folder, with back, forward
/// and search in the toolbar.
final class BrowserWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
  let browser: BrowserController
  let sidebar = SidebarController()
  private weak var app: AppController?
  private let initialDirectory: String

  /// The folder shown, or the one being opened.
  var directory: String { browser.history.current ?? initialDirectory }

  init(app: AppController, directory: String, launchTasks: Bool = false) {
    self.app = app
    initialDirectory = directory
    browser = BrowserController(options: app.options, store: app.store, pro: app.pro)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    super.init(window: window)

    let split = NSSplitViewController()
    let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
    sidebarItem.minimumThickness = 150
    sidebarItem.maximumThickness = 300
    split.addSplitViewItem(sidebarItem)
    split.addSplitViewItem(NSSplitViewItem(viewController: browser))
    split.splitView.autosaveName = "Browser"
    window.contentViewController = split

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

    sidebar.didSelect = { [weak browser] path in
      guard let browser else { return }
      Task { await browser.navigate(to: path) }
    }
    browser.didNavigate = { [weak self] path in
      self?.sidebar.highlight(path)
      let name = FileManager.default.displayName(atPath: path)
      self?.browser.searchItem?.searchField.placeholderString = String(localized: "Search “\(name)”", bundle: .module)
      self?.window?.toolbar?.validateVisibleItems()
      self?.app?.scheduleSave()
    }
    browser.openInNewTab = { [weak self] path in
      guard let self else { return }
      self.app?.openTab(at: path, nextTo: self)
    }
    browser.start(at: directory, launchTasks: launchTasks)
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
    browser.goToFolderPanel?.close()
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
    field.delegate = browser
    field.target = browser
    field.action = #selector(BrowserController.searchFieldChanged(_:))
    if let dir = browser.listing?.dir() {
      field.placeholderString = String(
        localized: "Search “\(FileManager.default.displayName(atPath: dir))”",
        bundle: .module
      )
    }
    browser.searchItem = item
    return item
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [.toggleSidebar, .sidebarTrackingSeparator, .back, .forward, .flexibleSpace, .search]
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
