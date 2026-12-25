import AppKit
import FuretCore

/// Finder tags by their color, a Finder label number from 1 (gray) to 7 (orange). Their names and
/// colors are the user's, as Finder shows them.
enum Tags {
  /// Finder's order: red, orange, yellow, green, blue, purple, gray.
  static let palette: [UInt8] = [6, 7, 5, 2, 4, 3, 1]

  nonisolated static func name(_ label: UInt8) -> String {
    let names = NSWorkspace.shared.fileLabels
    return Int(label) < names.count ? names[Int(label)] : ""
  }

  nonisolated static func color(_ label: UInt8) -> NSColor {
    let colors = NSWorkspace.shared.fileLabelColors
    return Int(label) < colors.count ? colors[Int(label)] : .systemGray
  }

  /// The colors' palette for items with tags of `colors` (one array per item): a color is on when
  /// every item has it, mixed when some do. `toggle` gets a color and whether it is now on.
  static func paletteItem(for colors: [[UInt8]], toggle: @escaping (UInt8, Bool) -> Void) -> NSMenuItem {
    var states = palette.map { label -> NSControl.StateValue in
      let count = colors.count(where: { $0.contains(label) })
      return count == 0 ? .off : count == colors.count ? .on : .mixed
    }
    let menu = NSMenu.palette(colors: palette.map(color), titles: palette.map(name)) { menu in
      for (index, item) in menu.items.enumerated() where item.state != states[index] {
        states[index] = item.state
        toggle(palette[index], item.state == .on)
      }
    }
    for (item, state) in zip(menu.items, states) { item.state = state }
    let item = NSMenuItem()
    item.submenu = menu
    return item
  }

  /// Overlapping dots, as Finder draws them after a name: three at most, the first one in front.
  static func dots(_ colors: [UInt8]) -> NSImage {
    let shown = Array(colors.prefix(3))
    if let image = dotsCache[shown] { return image }
    let size = NSSize(width: diameter + step * CGFloat(shown.count - 1), height: diameter)
    let image = NSImage(size: size, flipped: false) { _ in
      guard let context = NSGraphicsContext.current else { return false }
      for (index, label) in shown.enumerated().reversed() {
        let circle = NSRect(x: step * CGFloat(index), y: 0, width: diameter, height: diameter)
        // A ring cut out of the dots behind keeps each one apart, on any row color.
        context.compositingOperation = .destinationOut
        NSBezierPath(ovalIn: circle.insetBy(dx: -1.25, dy: -1.25)).fill()
        context.compositingOperation = .sourceOver
        color(label).setFill()
        NSBezierPath(ovalIn: circle).fill()
      }
      return true
    }
    dotsCache[shown] = image
    return image
  }

  /// A tag's color as the sidebar shows it, in the space of an icon.
  static func circle(_ label: UInt8) -> NSImage {
    NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
      color(label).setFill()
      NSBezierPath(ovalIn: NSRect(x: rect.midX - 5.5, y: rect.midY - 5.5, width: 11, height: 11)).fill()
      return true
    }
  }

  private static let diameter: CGFloat = 10
  private static let step: CGFloat = 6
  private static var dotsCache: [[UInt8]: NSImage] = [:]
}

/// File > Tags: the palette for the selection of the window in front.
final class TagsMenuDelegate: NSObject, NSMenuDelegate {
  static let shared = TagsMenuDelegate()

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let browser = NSApp.target(forAction: #selector(BrowserController.moveToTrash(_:))) as? BrowserController
    let rows = browser?.table.selectedRowIndexes ?? []
    let item =
      browser?.tagPalette(for: browser?.selectedPaths ?? [], rows: rows) ?? Tags.paletteItem(for: []) { _, _ in }
    item.isEnabled = !rows.isEmpty
    menu.autoenablesItems = false
    menu.addItem(item)
  }

  /// The palette has no shortcuts: key presses needn't build it.
  func menuHasKeyEquivalent(
    _ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
    action: UnsafeMutablePointer<Selector?>
  ) -> Bool {
    false
  }
}
