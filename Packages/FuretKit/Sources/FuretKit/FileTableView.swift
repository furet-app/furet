import AppKit

nonisolated enum KeyCode {
  static let `return`: UInt16 = 36
  static let space: UInt16 = 49
  static let delete: UInt16 = 51
  static let enter: UInt16 = 76
  static let down: UInt16 = 125
  static let up: UInt16 = 126
}

/// Keys the menus don't carry; ⌘ shortcuts come from the main menu.
final class FileTableView: NSTableView {
  weak var browser: BrowserController?

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
    guard modifiers.isEmpty else { return super.keyDown(with: event) }
    switch event.keyCode {
    case KeyCode.space: browser?.toggleQuickLook()
    case KeyCode.return, KeyCode.enter: browser?.renameSelection(nil)
    case KeyCode.delete: browser?.goToEnclosingFolder(nil)
    default: super.keyDown(with: event)
    }
  }
}

/// Frames set by hand: Auto Layout in 100+ cells costs ~15 ms on every reload.
final class FileCell: NSTableCellView {
  private static let textHeight: CGFloat = 17
  private static let iconSize: CGFloat = 18

  init(identifier: NSUserInterfaceItemIdentifier, withIcon: Bool, alignment: NSTextAlignment) {
    super.init(frame: .zero)
    self.identifier = identifier

    let text = NSTextField(labelWithString: "")
    text.lineBreakMode = .byTruncatingMiddle
    text.alignment = alignment
    text.font = .systemFont(ofSize: 13)
    addSubview(text)
    textField = text

    if withIcon {
      let icon = NSImageView()
      icon.imageScaling = .scaleProportionallyUpOrDown
      addSubview(icon)
      imageView = icon
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    var x: CGFloat = 4
    if let icon = imageView {
      icon.frame = NSRect(x: 2, y: (bounds.height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
      x = icon.frame.maxX + 6
    }
    textField?.frame = NSRect(
      x: x,
      y: (bounds.height - Self.textHeight) / 2,
      width: max(0, bounds.width - x - 4),
      height: Self.textHeight
    )
  }
}
