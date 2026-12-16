import AppKit

/// A sidebar entry: a section header, or a folder to open.
final class SidebarItem: NSObject {
  let title: String
  let path: String?
  let image: NSImage?
  let children: [SidebarItem]

  init(section title: String, children: [SidebarItem]) {
    self.title = title
    self.path = nil
    self.image = nil
    self.children = children
  }

  init(title: String, path: String, image: NSImage?) {
    self.title = title
    self.path = path
    self.image = image
    self.children = []
  }
}

/// Source list of favorite folders and mounted volumes.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
  let outline = NSOutlineView()
  private(set) var sections: [SidebarItem] = []
  private var current: String?
  private var selecting = false
  /// A folder was picked.
  var didSelect: ((String) -> Void)?

  override func loadView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("place"))
    outline.addTableColumn(column)
    outline.setAccessibilityIdentifier("sidebar")
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.style = .sourceList
    outline.rowSizeStyle = .default
    outline.floatsGroupRows = false
    outline.dataSource = self
    outline.delegate = self

    let scrollView = NSScrollView()
    scrollView.documentView = outline
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.drawsBackground = false
    view = scrollView

    let center = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification,
    ] {
      center.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
    }
    reloadSections()
  }

  @objc private func volumesChanged(_ notification: Notification) {
    reloadSections()
  }

  private func reloadSections() {
    let favorites = Place.allCases.map { place in
      SidebarItem(
        title: FileManager.default.displayName(atPath: place.path),
        path: place.path,
        image: NSImage(systemSymbolName: place.symbol, accessibilityDescription: nil)
      )
    }
    let volumes =
      (FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: [.volumeLocalizedNameKey],
        options: [.skipHiddenVolumes]
      ) ?? []).map { url in
        SidebarItem(
          title: (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName)
            ?? url.lastPathComponent,
          path: url.path,
          image: NSWorkspace.shared.icon(forFile: url.path)
        )
      }
    sections = [
      SidebarItem(section: String(localized: "Favorites", bundle: .module), children: favorites),
      SidebarItem(section: String(localized: "Locations", bundle: .module), children: volumes),
    ]
    outline.reloadData()
    for section in sections { outline.expandItem(section) }
    if let current { highlight(current) }
  }

  /// Selects the entry of `path`, or nothing when it is not in the sidebar.
  func highlight(_ path: String) {
    current = path
    let item = sections.lazy.flatMap(\.children).first { $0.path == path }
    let row = item.map { outline.row(forItem: $0) } ?? -1
    selecting = true
    if row >= 0 {
      outline.selectRowIndexes([row], byExtendingSelection: false)
    } else {
      outline.deselectAll(nil)
    }
    selecting = false
  }

  // MARK: Data source and delegate

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    (item as? SidebarItem)?.children.count ?? sections.count
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    (item as? SidebarItem)?.children[index] ?? sections[index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    !((item as? SidebarItem)?.children.isEmpty ?? true)
  }

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
    (item as? SidebarItem)?.path == nil
  }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
    (item as? SidebarItem)?.path != nil
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let item = item as? SidebarItem else { return nil }
    let isHeader = item.path == nil
    let identifier = NSUserInterfaceItemIdentifier(isHeader ? "header" : "place")
    let cell =
      outlineView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
      ?? Self.makeCell(identifier, withImage: !isHeader)
    cell.textField?.stringValue = item.title
    cell.imageView?.image = item.image
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !selecting, let item = outline.item(atRow: outline.selectedRow) as? SidebarItem, let path = item.path
    else { return }
    current = path
    didSelect?(path)
  }

  private static func makeCell(_ identifier: NSUserInterfaceItemIdentifier, withImage: Bool) -> NSTableCellView {
    let cell = NSTableCellView()
    cell.identifier = identifier
    let text = NSTextField(labelWithString: "")
    text.lineBreakMode = .byTruncatingTail
    text.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(text)
    cell.textField = text
    var constraints = [
      text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ]
    if withImage {
      let image = NSImageView()
      image.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(image)
      cell.imageView = image
      constraints += [
        image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
        image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        image.widthAnchor.constraint(equalToConstant: 18),
        image.heightAnchor.constraint(equalToConstant: 18),
        text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
      ]
    } else {
      constraints.append(text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
    }
    NSLayoutConstraint.activate(constraints)
    return cell
  }
}
