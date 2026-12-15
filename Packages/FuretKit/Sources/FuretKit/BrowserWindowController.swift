import AppKit

/// What the app was launched with: environment variables for development and benchmarks.
public struct LaunchOptions: Sendable {
  /// `FURET_DIR`: the folder to open, home by default.
  public var directory: String
  /// `FURET_BENCH=1` scrolls and sorts by itself, prints timings and quits; `FURET_BENCH=sort` only sorts.
  public var bench: Bench.Mode?
  /// `FURET_SNAPSHOT=<png>` captures the window once it settled, then quits.
  public var snapshot: String?

  public init(directory: String, bench: Bench.Mode? = nil, snapshot: String? = nil) {
    self.directory = directory
    self.bench = bench
    self.snapshot = snapshot
  }

  public static func fromEnvironment() -> LaunchOptions {
    let env = ProcessInfo.processInfo.environment
    return LaunchOptions(
      directory: env["FURET_DIR"] ?? FileManager.default.homeDirectoryForCurrentUser.path,
      bench: env["FURET_BENCH"].map { $0 == "sort" ? .sortsOnly : .scrollAndSort },
      snapshot: env["FURET_SNAPSHOT"]
    )
  }
}

public final class BrowserWindowController: NSWindowController {
  public convenience init(options: LaunchOptions) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false
    )
    let browser = BrowserController(options: options)
    window.contentViewController = browser
    window.setContentSize(NSSize(width: 1000, height: 700))
    window.center()
    self.init(window: window)
    windowFrameAutosaveName = "Browser"
    browser.start()
  }

  public override func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    if let browser = window?.contentViewController as? BrowserController {
      window?.makeFirstResponder(browser.table)
    }
  }
}

public enum MainMenu {
  public static func make() -> NSMenu {
    let menu = NSMenu()
    let appItem = NSMenuItem()
    let app = NSMenu()
    app.addItem(
      withTitle: String(localized: "About Furet", bundle: .module),
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: ""
    )
    app.addItem(.separator())
    app.addItem(
      withTitle: String(localized: "Hide Furet", bundle: .module),
      action: #selector(NSApplication.hide(_:)),
      keyEquivalent: "h"
    )
    app.addItem(
      withTitle: String(localized: "Quit Furet", bundle: .module),
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    )
    appItem.submenu = app
    menu.addItem(appItem)

    let windowItem = NSMenuItem()
    let window = NSMenu(title: String(localized: "Window", bundle: .module))
    window.addItem(
      withTitle: String(localized: "Minimize", bundle: .module),
      action: #selector(NSWindow.performMiniaturize(_:)),
      keyEquivalent: "m"
    )
    window.addItem(
      withTitle: String(localized: "Close", bundle: .module),
      action: #selector(NSWindow.performClose(_:)),
      keyEquivalent: "w"
    )
    windowItem.submenu = window
    menu.addItem(windowItem)
    NSApp.windowsMenu = window
    return menu
  }
}
