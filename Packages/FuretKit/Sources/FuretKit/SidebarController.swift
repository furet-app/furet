import AppKit

/// A sidebar entry: a section header, or a folder to open.
final class SidebarItem: NSObject {
  let title: String
  let path: String?
  let image: NSImage?
  let children: [SidebarItem]
  let ejectable: Bool

  init(section title: String, children: [SidebarItem]) {
    self.title = title
    self.path = nil
    self.image = nil
    self.children = children
    self.ejectable = false
  }

  init(title: String, path: String, image: NSImage?, ejectable: Bool = false) {
    self.title = title
    self.path = path
    self.image = image
    self.children = []
    self.ejectable = ejectable
  }
}

/// Source list of favorite folders and mounted volumes.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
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
    outline.menu = NSMenu()
    outline.menu?.delegate = self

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
          image: NSWorkspace.shared.icon(forFile: url.path),
          ejectable: Volumes.isEjectable(url.path)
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
    let identifier = NSUserInterfaceItemIdentifier(isHeader ? "header" : item.ejectable ? "volume" : "place")
    let cell =
      outlineView.makeView(withIdentifier: identifier, owner: nil) as? NSTableCellView
      ?? makeCell(identifier, withImage: !isHeader, ejectButton: item.ejectable)
    cell.textField?.stringValue = item.title
    cell.imageView?.image = item.image
    let eject = cell.subviews.lazy.compactMap { $0 as? NSButton }.first
    eject?.setAccessibilityLabel(String(localized: "Eject “\(item.title)”", bundle: .module))
    return cell
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !selecting, let item = outline.item(atRow: outline.selectedRow) as? SidebarItem, let path = item.path
    else { return }
    current = path
    didSelect?(path)
  }

  // MARK: Eject

  @objc private func ejectClicked(_ sender: NSView) {
    let row = outline.row(for: sender)
    if let path = (outline.item(atRow: row) as? SidebarItem)?.path { eject(path) }
  }

  @objc private func ejectFromMenu(_ sender: NSMenuItem) {
    if let path = sender.representedObject as? String { eject(path) }
  }

  private func eject(_ path: String) {
    Task {
      do {
        try await Volumes.eject(path)
      } catch {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
          localized: "Couldn't eject “\(FileManager.default.displayName(atPath: path))”", bundle: .module)
        alert.informativeText = error.localizedDescription
        if let window = view.window { alert.beginSheetModal(for: window, completionHandler: nil) }
      }
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let item = outline.item(atRow: outline.clickedRow) as? SidebarItem, item.ejectable, let path = item.path
    else { return }
    let eject = menu.addItem(
      withTitle: String(localized: "Eject “\(item.title)”", bundle: .module),
      action: #selector(ejectFromMenu(_:)),
      keyEquivalent: ""
    )
    eject.target = self
    eject.representedObject = path
  }

  private func makeCell(_ identifier: NSUserInterfaceItemIdentifier, withImage: Bool, ejectButton: Bool)
    -> NSTableCellView
  {
    let cell = NSTableCellView()
    cell.identifier = identifier
    let text = NSTextField(labelWithString: "")
    text.lineBreakMode = .byTruncatingTail
    text.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(text)
    cell.textField = text
    var constraints = [
      text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
    ]
    if ejectButton {
      let button = NSButton(
        image: NSImage(
          systemSymbolName: "eject.fill", accessibilityDescription: String(localized: "Eject", bundle: .module))
          ?? NSImage(),
        target: self,
        action: #selector(ejectClicked(_:))
      )
      button.isBordered = false
      button.contentTintColor = .secondaryLabelColor
      button.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(button)
      constraints += [
        button.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
        button.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        text.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -4),
      ]
    } else {
      constraints.append(text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4))
    }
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
