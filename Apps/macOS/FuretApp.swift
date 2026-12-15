import AppKit
import FuretKit

@main
enum FuretApp {
  static func main() {
    let app = NSApplication.shared
    // NSApplication holds its delegate weakly.
    let controller = AppController(options: .fromEnvironment())
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
  }
}
