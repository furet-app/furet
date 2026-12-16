import AppKit
import FuretCore

/// Get Info: one window per item, which measures a folder's content as Finder does.
final class InfoWindowController: NSWindowController, NSWindowDelegate {
  /// Finder opens one window per item too; past this many it would bury the screen.
  static let limit = 10
  private static var open: [String: InfoWindowController] = [:]

  let path: String
  private let sizeField = NSTextField(wrappingLabelWithString: "")
  private let headerSize = NSTextField(labelWithString: "")
  private var measure: Measure?
  private var poll: Task<Void, Never>?

  /// Shows the window of each item, or brings it forward if it is already open.
  static func show(_ paths: [String], cascadingFrom anchor: NSWindow?) {
    var point = anchor.map { NSPoint(x: $0.frame.minX + 40, y: $0.frame.maxY - 40) }
    for path in paths.prefix(limit) {
      if let shown = open[path] {
        shown.showWindow(nil)
        continue
      }
      let controller = InfoWindowController(path: path)
      open[path] = controller
      if let window = controller.window, let start = point { point = window.cascadeTopLeft(from: start) }
      controller.showWindow(nil)
    }
  }

  init(path: String) {
    self.path = path
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 340, height: 300),
      styleMask: [.titled, .closable, .miniaturizable],
      backing: .buffered,
      defer: true
    )
    window.isReleasedWhenClosed = false
    window.title = String(localized: "\(FileManager.default.displayName(atPath: path)) Info", bundle: .module)
    window.setAccessibilityIdentifier("info")
    super.init(window: window)
    window.delegate = self
    window.contentView = makeContent()
    window.setContentSize(window.contentView?.fittingSize ?? window.frame.size)
    startMeasure()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func windowWillClose(_ notification: Notification) {
    poll?.cancel()
    measure?.cancel()
    Self.open[path] = nil
  }

  // MARK: Content

  private func makeContent() -> NSView {
    let url = URL(fileURLWithPath: path)
    let values = try? url.resourceValues(forKeys: [
      .localizedTypeDescriptionKey, .creationDateKey, .contentModificationDateKey, .isDirectoryKey,
    ])

    let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: path))
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
    let name = NSTextField(labelWithString: FileManager.default.displayName(atPath: path))
    name.font = .boldSystemFont(ofSize: 13)
    name.lineBreakMode = .byTruncatingMiddle
    name.isSelectable = true
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    headerSize.textColor = .secondaryLabelColor
    headerSize.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    let titles = NSStackView(views: [name, headerSize])
    titles.orientation = .vertical
    titles.alignment = .leading
    titles.spacing = 2
    let header = NSStackView(views: [icon, titles])
    header.spacing = 10

    var rows: [(String, NSView)] = [
      (String(localized: "Kind:", bundle: .module), Self.value(values?.localizedTypeDescription ?? "")),
      (String(localized: "Size:", bundle: .module), sizeField),
      (String(localized: "Where:", bundle: .module), Self.value(Self.location(of: path))),
    ]
    if let created = values?.creationDate {
      rows.append((String(localized: "Created:", bundle: .module), Self.value(Self.date(created))))
    }
    if let modified = values?.contentModificationDate {
      rows.append((String(localized: "Modified:", bundle: .module), Self.value(Self.date(modified))))
    }
    if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String,
      values?.isDirectory == true
    {
      rows.append((String(localized: "Version:", bundle: .module), Self.value(version)))
    }
    sizeField.stringValue = String(localized: "Calculating…", bundle: .module)
    sizeField.isSelectable = true
    sizeField.setAccessibilityIdentifier("size")

    let grid = NSGridView(
      views: rows.map { title, value in
        let label = NSTextField(labelWithString: title)
        label.textColor = .secondaryLabelColor
        return [label, value]
      }
    )
    grid.column(at: 0).xPlacement = .trailing
    grid.rowAlignment = .firstBaseline
    grid.rowSpacing = 6
    grid.columnSpacing = 8
    grid.column(at: 1).width = 220

    let separator = NSBox()
    separator.boxType = .separator
    let stack = NSStackView(views: [header, separator, grid])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 18, right: 16)
    separator.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
    stack.widthAnchor.constraint(equalToConstant: 340).isActive = true
    return stack
  }

  private static func value(_ text: String) -> NSTextField {
    let field = NSTextField(wrappingLabelWithString: text)
    field.isSelectable = true
    return field
  }

  /// The enclosing folder, with the home folder as "~".
  private static func location(of path: String) -> String {
    ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
  }

  private static func date(_ date: Date) -> String {
    date.formatted(date: .complete, time: .shortened)
  }

  // MARK: Size

  /// Measures off the main thread and shows the count as it grows.
  private func startMeasure() {
    let measure = Measure.start(path: path)
    self.measure = measure
    let isFolder = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    poll = Task { [weak self] in
      while !Task.isCancelled {
        let progress = measure.progress()
        self?.show(progress, isFolder: isFolder)
        if progress.done { return }
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
  }

  private func show(_ progress: SizeProgress, isFolder: Bool) {
    guard progress.done else {
      sizeField.stringValue = String(
        localized: "Calculating… \(progress.items.formatted()) items so far", bundle: .module)
      return
    }
    sizeField.stringValue = Self.sizeText(progress, isFolder: isFolder)
    headerSize.stringValue = Format.size(progress.bytes)
  }

  /// Finder's wording: "1,234 bytes (4 KB on disk)", "for 12 items" after a folder's.
  static func sizeText(_ progress: SizeProgress, isFolder: Bool) -> String {
    let bytes = progress.bytes.formatted()
    let onDisk = Format.size(progress.onDisk)
    guard isFolder else { return String(localized: "\(bytes) bytes (\(onDisk) on disk)", bundle: .module) }
    return progress.items == 1
      ? String(localized: "\(bytes) bytes (\(onDisk) on disk) for 1 item", bundle: .module)
      : String(localized: "\(bytes) bytes (\(onDisk) on disk) for \(progress.items.formatted()) items", bundle: .module)
  }
}
