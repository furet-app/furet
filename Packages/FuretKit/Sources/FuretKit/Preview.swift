import AppKit
import ImageIO
import Quartz

/// View > Show Preview: the selected item at the side of the window, as Quick Look draws it, with
/// what Get Info would say of it. With nothing selected it shows the folder; with several items,
/// how many there are.
final class PreviewController: NSViewController {
  private let quickLook = QLPreviewView(frame: .zero, style: .compact)!
  /// In Quick Look's place for several items: their icons stacked.
  private let stack = NSImageView()
  private let name = NSTextField(wrappingLabelWithString: "")
  /// Holds the grid of facts, made anew for each item.
  private let details = NSStackView()
  /// The items shown: a selection change that brings the same ones loads nothing.
  private(set) var shown: [String] = []
  private var pending: Task<Void, Never>?

  override func loadView() {
    quickLook.shouldCloseWithWindow = false
    quickLook.autostarts = true
    name.font = .systemFont(ofSize: 13, weight: .semibold)
    name.alignment = .center
    name.maximumNumberOfLines = 3
    name.lineBreakMode = .byWordWrapping
    name.cell?.truncatesLastVisibleLine = true
    name.isSelectable = true

    let root = NSView()
    stack.imageScaling = .scaleProportionallyUpOrDown
    for view in [quickLook, stack, name, details] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }
    let square = quickLook.heightAnchor.constraint(equalTo: quickLook.widthAnchor)
    square.priority = .defaultHigh
    NSLayoutConstraint.activate([
      quickLook.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 12),
      quickLook.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
      quickLook.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
      square,
      quickLook.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
      stack.centerXAnchor.constraint(equalTo: quickLook.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: quickLook.centerYAnchor),
      stack.widthAnchor.constraint(equalToConstant: 128),
      stack.heightAnchor.constraint(equalToConstant: 128),
      name.topAnchor.constraint(equalTo: quickLook.bottomAnchor, constant: 12),
      name.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      name.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      details.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 12),
      details.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      details.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 16),
      details.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -16),
    ])
    view = root
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    // A wrapping label needs its width to know how many lines it takes.
    name.preferredMaxLayoutWidth = name.frame.width
  }

  /// Shows the selection, or `folder` when nothing is selected.
  func show(_ selection: [String], in folder: String) {
    let items = selection.isEmpty ? [folder] : selection
    guard items != shown else { return }
    shown = items
    pending?.cancel()
    pending = Task {
      // Arrow keys held down go through many items: only the one the selection stops on loads.
      try? await Task.sleep(for: .milliseconds(50))
      guard !Task.isCancelled else { return }
      await load(items)
    }
  }

  /// Shows again what changed on disk.
  func refresh() {
    let items = shown
    shown = []
    if let folder = items.first { show(items, in: folder) }
  }

  private func load(_ items: [String]) async {
    guard items.count == 1, let path = items.first else {
      quickLook.previewItem = nil
      quickLook.isHidden = true
      stack.image = NSWorkspace.shared.icon(forFiles: items)
      stack.isHidden = false
      name.stringValue = String(localized: "\(items.count) items", bundle: .module)
      fill([])
      let total = await Task.detached { Facts.totalSize(items) }.value
      guard shown == items, total > 0 else { return }
      fill([(String(localized: "Size:", bundle: .module), Format.size(total))])
      return
    }
    quickLook.isHidden = false
    stack.isHidden = true
    quickLook.previewItem = NSURL(fileURLWithPath: path)
    name.stringValue = FileManager.default.displayName(atPath: path)
    let facts = await Task.detached { Facts(path: path) }.value
    guard shown == items else { return }
    fill(facts.rows)
  }

  private func fill(_ facts: [(String, String)]) {
    let grid = NSGridView(
      views: facts.map { title, value in
        let label = NSTextField(labelWithString: title)
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let field = NSTextField(labelWithString: value)
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.lineBreakMode = .byTruncatingMiddle
        field.isSelectable = true
        return [label, field]
      })
    grid.rowSpacing = 5
    grid.columnSpacing = 8
    grid.rowAlignment = .firstBaseline
    if grid.numberOfColumns > 0 { grid.column(at: 0).xPlacement = .trailing }
    details.setViews([grid], in: .top)
  }
}

/// What the preview says of a file: its kind, size, dates, and dimensions or duration when it has
/// them. Read off the main thread.
nonisolated private struct Facts: Sendable {
  var kind: String?
  var size: Int?
  var dimensions: (Int, Int)?
  var duration: Double?
  var created: Date?
  var modified: Date?

  init(path: String) {
    let url = URL(fileURLWithPath: path)
    let values = try? url.resourceValues(forKeys: [
      .localizedTypeDescriptionKey, .fileSizeKey, .isDirectoryKey, .creationDateKey, .contentModificationDateKey,
    ])
    kind = values?.localizedTypeDescription
    size = values?.isDirectory == true ? nil : values?.fileSize
    created = values?.creationDate
    modified = values?.contentModificationDate
    let item = MDItemCreateWithURL(nil, url as CFURL)
    let spotlight = { (attribute: CFString) in item.flatMap { MDItemCopyAttribute($0, attribute) } }
    if let width = spotlight(kMDItemPixelWidth) as? Int, let height = spotlight(kMDItemPixelHeight) as? Int,
      width > 0, height > 0
    {
      dimensions = (width, height)
    } else {
      // Spotlight hasn't been everywhere (other volumes): the image's own header.
      dimensions = Self.imageSize(url)
    }
    duration = (spotlight(kMDItemDurationSeconds) as? Double).flatMap { $0 > 0 ? $0 : nil }
  }

  /// What the files among `paths` weigh; folders aren't measured.
  static func totalSize(_ paths: [String]) -> UInt64 {
    paths.reduce(0) { total, path in
      let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
      return total + (values?.isDirectory == true ? 0 : UInt64(values?.fileSize ?? 0))
    }
  }

  private static func imageSize(_ url: URL) -> (Int, Int)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { return nil }
    return (width, height)
  }

  @MainActor var rows: [(String, String)] {
    var rows: [(String, String)] = []
    if let kind { rows.append((String(localized: "Kind:", bundle: .module), kind)) }
    if let size { rows.append((String(localized: "Size:", bundle: .module), Format.size(UInt64(size)))) }
    if let (width, height) = dimensions {
      rows.append((String(localized: "Dimensions:", bundle: .module), "\(width) × \(height)"))
    }
    if let duration {
      let pattern: Duration.TimeFormatStyle.Pattern = duration >= 3600 ? .hourMinuteSecond : .minuteSecond
      rows.append(
        (String(localized: "Duration:", bundle: .module), Duration.seconds(duration).formatted(.time(pattern: pattern)))
      )
    }
    if let created {
      rows.append((String(localized: "Created:", bundle: .module), Format.date(created.timeIntervalSince1970)))
    }
    if let modified {
      rows.append((String(localized: "Modified:", bundle: .module), Format.date(modified.timeIntervalSince1970)))
    }
    return rows
  }
}
