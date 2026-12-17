import AppKit

nonisolated enum KeyCode {
  static let `return`: UInt16 = 36
  static let tab: UInt16 = 48
  static let space: UInt16 = 49
  static let delete: UInt16 = 51
  static let enter: UInt16 = 76
  static let left: UInt16 = 123
  static let right: UInt16 = 124
  static let down: UInt16 = 125
  static let up: UInt16 = 126
}

/// Keys the menus don't carry; ⌘ shortcuts come from the main menu.
final class FileTableView: NSTableView {
  weak var browser: BrowserController?

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    browser?.didBecomeActive?()
    return true
  }

  override func keyDown(with event: NSEvent) {
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
    // Finder's list view: → shows a folder's content, ← hides it; with ⌥, every folder inside too.
    if event.keyCode == KeyCode.right || event.keyCode == KeyCode.left,
      modifiers.isSubset(of: [.option, .command]), let browser
    {
      let recursive = modifiers.contains(.option)
      if event.keyCode == KeyCode.right {
        browser.expandSelection(recursive: recursive)
      } else {
        browser.collapseSelection()
      }
      return
    }
    guard modifiers.isEmpty else { return super.keyDown(with: event) }
    switch event.keyCode {
    case KeyCode.space: browser?.toggleQuickLook()
    case KeyCode.return, KeyCode.enter: browser?.renameSelection(nil)
    case KeyCode.delete: browser?.goToEnclosingFolder(nil)
    case KeyCode.tab where browser?.focusOtherPane() == true: break
    default: super.keyDown(with: event)
    }
  }
}

/// Frames set by hand: Auto Layout in 100+ cells costs ~15 ms on every reload.
final class FileCell: NSTableCellView {
  private static let textHeight: CGFloat = 17
  private static let iconSize: CGFloat = 18
  private static let disclosureWidth: CGFloat = 14
  private static let indentation: CGFloat = 16

  /// The name column's triangle, which shows a folder's content under its row.
  let disclosure: NSButton?
  private var depth = 0
  private var reservesDisclosure = true

  init(identifier: NSUserInterfaceItemIdentifier, withIcon: Bool, alignment: NSTextAlignment) {
    if withIcon {
      let disclosure = NSButton()
      disclosure.bezelStyle = .disclosure
      disclosure.setButtonType(.onOff)
      disclosure.title = ""
      disclosure.isHidden = true
      disclosure.setAccessibilityLabel(String(localized: "Show Content", bundle: .module))
      self.disclosure = disclosure
    } else {
      disclosure = nil
    }
    super.init(frame: .zero)
    self.identifier = identifier
    if let disclosure { addSubview(disclosure) }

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

  /// `expanded` nil: no triangle, the row is not a folder. Search results reserve no room for it.
  func showOutline(depth: Int, expanded: Bool?, reservesDisclosure: Bool) {
    guard let disclosure else { return }
    disclosure.isHidden = expanded == nil
    disclosure.state = expanded == true ? .on : .off
    if depth != self.depth || reservesDisclosure != self.reservesDisclosure {
      self.depth = depth
      self.reservesDisclosure = reservesDisclosure
      needsLayout = true
    }
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 4
    if let disclosure {
      x = CGFloat(depth) * Self.indentation
      disclosure.frame = NSRect(x: x, y: (bounds.height - 16) / 2, width: Self.disclosureWidth, height: 16)
      if reservesDisclosure { x += Self.disclosureWidth + 2 }
    }
    if let icon = imageView {
      icon.frame = NSRect(x: x + 2, y: (bounds.height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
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
