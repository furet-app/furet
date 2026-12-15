import AppKit
import FuretKit

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
  // NSApplication holds its delegate weakly.
  private static let shared = AppDelegate()
  private var browser: BrowserWindowController?

  static func main() {
    let app = NSApplication.shared
    app.delegate = shared
    app.run()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.mainMenu = MainMenu.make()
    let browser = BrowserWindowController(options: .fromEnvironment())
    browser.showWindow(nil)
    self.browser = browser
    NSApp.activate()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
