import AppKit
import FuretCore

/// The app: its browser windows and their tabs, saved as they change and opened again at launch.
public final class AppController: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  let options: LaunchOptions
  let store: Store
  let pro: ProController
  private(set) var windows: [BrowserWindowController] = []
  private var savePending = false
  /// Quitting: windows closing now must not empty the saved session.
  private var terminating = false
  /// Furet > Check for Updates: the updater lives in the app target, release builds only.
  public var checkForUpdates: (target: AnyObject, action: Selector)?
  #if DEBUG
    var control: ControlServer?
  #endif

  public convenience init(options: LaunchOptions) {
    self.init(options: options, store: options.openStore())
  }

  init(options: LaunchOptions, store: Store) {
    self.options = options
    self.store = store
    pro = ProController(store: store)
    super.init()
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.mainMenu = MainMenu.make(checkForUpdates: checkForUpdates)
    #if DEBUG
      startControl()
    #endif
    launch()
    NSApp.activate()
    pro.recordUse()
    Task { await pro.validateIfNeeded() }
  }

  /// A Mac left on with Furet open counts one day of the trial each day it is used.
  public func applicationDidBecomeActive(_ notification: Notification) {
    pro.recordUse()
  }

  /// Furet > Furet Pro…
  @objc public func showPro(_ sender: Any?) {
    ProWindowController.show(pro)
  }

  /// View > Show Folder Sizes. While Pro is locked, turning it on opens the Furet Pro window:
  /// the sizes show once a trial starts or a license is activated.
  @objc public func toggleFolderSizes(_ sender: Any?) {
    let shows = !showsFolderSizes
    do {
      try store.setShowsFolderSizes(shows: shows)
    } catch {
      log.error("cannot save the folder sizes setting: \(FileOperations.message(error), privacy: .public)")
    }
    if shows { _ = pro.unlock(.folderSizes) }
    NotificationCenter.default.post(name: BrowserController.folderSizesDidChange, object: nil)
  }

  private var showsFolderSizes: Bool { pro.unlocked && ((try? store.showsFolderSizes()) ?? false) }

  public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(toggleFolderSizes(_:)) { menuItem.state = showsFolderSizes ? .on : .off }
    return true
  }

  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    saveSession()
    terminating = true
    return .terminateNow
  }

  public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

  /// `FURET_DIR` alone when given, else the windows of last time, else home. The first window
  /// runs the search, snapshot or benchmark asked for.
  func launch() {
    let session = options.directory == nil ? (try? store.session()) ?? [] : []
    if session.isEmpty {
      let controller = makeWindow(at: options.directory ?? Self.home, launchTasks: true)
      controller.window?.center()
      controller.showWindow(nil)
    } else {
      restore(session)
    }
  }

  // MARK: Windows and tabs

  /// File > New Window: home, cascaded from the front window.
  @objc public func newWindow(_ sender: Any?) {
    openWindow(at: Self.home)
  }

  @discardableResult
  func openWindow(at dir: String) -> BrowserWindowController {
    let controller = makeWindow(at: dir)
    if let window = controller.window {
      if let front = NSApp.orderedWindows.first(where: { self.controller(for: $0) != nil }) {
        window.setFrame(front.frame, display: false)
        window.cascadeTopLeft(from: front.cascadeTopLeft(from: .zero))
      } else {
        window.center()
      }
    }
    controller.showWindow(nil)
    return controller
  }

  /// A tab right after `neighbor`'s, made the selected one.
  @discardableResult
  func openTab(at dir: String, nextTo neighbor: BrowserWindowController) -> BrowserWindowController {
    let controller = makeWindow(at: dir)
    if let window = controller.window, let host = neighbor.window {
      host.addTabbedWindow(window, ordered: .above)
      controller.showWindow(nil)
    }
    scheduleSave()
    return controller
  }

  private func makeWindow(at dir: String, second: String? = nil, launchTasks: Bool = false)
    -> BrowserWindowController
  {
    let controller = BrowserWindowController(app: self, directory: dir, second: second, launchTasks: launchTasks)
    windows.append(controller)
    return controller
  }

  func windowWillClose(_ controller: BrowserWindowController) {
    windows.removeAll { $0 === controller }
    scheduleSave()
  }

  func controller(for window: NSWindow) -> BrowserWindowController? {
    windows.first { $0.window === window }
  }

  static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

  // MARK: Session

  /// Saves once the current event is handled: a burst of changes writes once.
  func scheduleSave() {
    guard !savePending, !terminating else { return }
    savePending = true
    Task {
      savePending = false
      saveSession()
    }
  }

  func saveSession() {
    guard !terminating else { return }
    do {
      try store.saveSession(windows: session())
    } catch {
      log.error("cannot save the windows: \(FileOperations.message(error), privacy: .public)")
    }
  }

  /// The windows, frontmost first, each with its tabs in order.
  func session() -> [SessionWindow] {
    var seen = Set<ObjectIdentifier>()
    var saved: [SessionWindow] = []
    // Windows not on screen (tests, minimized) come after the ordered ones.
    for window in NSApp.orderedWindows + windows.compactMap(\.window) {
      guard controller(for: window) != nil, !seen.contains(ObjectIdentifier(window)) else { continue }
      let group = (window.tabGroup?.windows ?? [window]).filter { controller(for: $0) != nil }
      seen.formUnion(group.map(ObjectIdentifier.init))
      let selected = window.tabGroup?.selectedWindow ?? window
      saved.append(
        SessionWindow(
          frame: window.frameDescriptor,
          tabs: group.compactMap { controller(for: $0)?.sessionTab },
          selected: UInt32(group.firstIndex { $0 === selected } ?? 0)
        )
      )
    }
    return saved
  }

  /// Back to front, so the frontmost window ends in front. A folder gone since opens its
  /// nearest existing parent.
  func restore(_ session: [SessionWindow]) {
    for saved in session.reversed() {
      let tabs = saved.tabs.map {
        makeWindow(at: Self.existingFolder($0.path), second: $0.second.map(Self.existingFolder))
      }
      guard let first = tabs.first, let window = first.window else { continue }
      if !saved.frame.isEmpty { window.setFrame(from: saved.frame) }
      first.showWindow(nil)
      var previous = window
      for tab in tabs.dropFirst() {
        guard let tabWindow = tab.window else { continue }
        previous.addTabbedWindow(tabWindow, ordered: .above)
        previous = tabWindow
      }
      let selected = tabs[min(Int(saved.selected), tabs.count - 1)]
      selected.showWindow(nil)
    }
  }

  static func existingFolder(_ path: String) -> String {
    var dir = path
    var isDirectory: ObjCBool = false
    while dir != "/"
      && !(FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory) && isDirectory.boolValue)
    {
      dir = (dir as NSString).deletingLastPathComponent
    }
    return dir
  }
}
