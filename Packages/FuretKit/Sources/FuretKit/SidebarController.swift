import AppKit
import FuretCore

extension NSPasteboard.PasteboardType {
  /// A favorite dragged within the sidebar: its path.
  static let favorite = NSPasteboard.PasteboardType("app.furet.favorite")
}

/// A sidebar entry: a section header, a folder to open, or a Finder tag to search the Mac for.
final class SidebarItem: NSObject {
  let title: String
  let path: String?
  /// The color of a tag entry, whose name is the title.
  let tag: UInt8?
  let image: NSImage?
  let children: [SidebarItem]
  let ejectable: Bool

  init(section title: String, children: [SidebarItem]) {
    self.title = title
    self.path = nil
    self.tag = nil
    self.image = nil
    self.children = children
    self.ejectable = false
  }

  init(title: String, path: String, image: NSImage?, ejectable: Bool = false) {
    self.title = title
    self.path = path
    self.tag = nil
    self.image = image
    self.children = []
    self.ejectable = ejectable
  }

  init(tag: UInt8) {
    self.title = Tags.name(tag)
    self.path = nil
    self.tag = tag
    self.image = Tags.circle(tag)
    self.children = []
    self.ejectable = false
  }

  var isHeader: Bool { path == nil && tag == nil }
}

/// Source list of favorite folders, mounted volumes and Finder's color tags. Folders dragged
/// between favorites join them, favorites drag to a new place, items dropped on a folder go into
/// it and items dropped on a tag get it, like Finder.
final class SidebarController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
  let outline = NSOutlineView()
  private let store: Store
  private(set) var sections: [SidebarItem] = []
  private var current: String?
  private var currentTag: String?
  private var selecting = false
  /// A folder was picked.
  var didSelect: ((String) -> Void)?
  /// A tag was picked, by its name.
  var didSelectTag: ((String) -> Void)?
  /// Items dropped on a tag: they get it.
  var tag: ((_ paths: [String], _ color: UInt8) -> Void)?
  /// Items dropped on a folder: move, copy or alias them into it.
  var drop: ((_ paths: [String], _ folder: String, _ operation: NSDragOperation) -> Void)?

  init(store: Store) {
    self.store = store
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var favorites: SidebarItem? { sections.first }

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
    outline.registerForDraggedTypes([.favorite, .fileURL])
    outline.setDraggingSourceOperationMask(.move, forLocal: true)
    outline.draggingDestinationFeedbackStyle = .sourceList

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
    center.addObserver(
      self, selector: #selector(volumesChanged), name: NSWorkspace.didChangeFileLabelsNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(volumesChanged), name: Favorites.didChange, object: nil)
    reloadSections()
  }

  @objc private func volumesChanged(_ notification: Notification) {
    reloadSections()
  }

  private func reloadSections() {
    // A favorite that is gone hides until it comes back, a disk plugged in again for one.
    let favorites = Favorites.paths(store).filter { FileManager.default.fileExists(atPath: $0) }.map { path in
      SidebarItem(
        title: FileManager.default.displayName(atPath: path),
        path: path,
        image: NSImage(
          systemSymbolName: Place.allCases.first { $0.path == path }?.symbol ?? "folder",
          accessibilityDescription: nil)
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
      SidebarItem(section: String(localized: "Tags", bundle: .module), children: Tags.palette.map(SidebarItem.init)),
    ]
    outline.reloadData()
    for section in sections { outline.expandItem(section) }
    if let currentTag {
      highlight(tag: currentTag)
    } else if let current {
      highlight(current)
    }
  }

  /// Selects the entry of `path`, or nothing when it is not in the sidebar.
  func highlight(_ path: String) {
    current = path
    currentTag = nil
    select(sections.lazy.flatMap(\.children).first { $0.path == path })
  }

  /// Selects the tag named `name`, while the Mac is searched for it.
  func highlight(tag name: String) {
    currentTag = name
    select(sections.lazy.flatMap(\.children).first { $0.tag != nil && $0.title.lowercased() == name.lowercased() })
  }

  private func select(_ item: SidebarItem?) {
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
    (item as? SidebarItem)?.isHeader == true
  }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
    (item as? SidebarItem)?.isHeader == false
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let item = item as? SidebarItem else { return nil }
    let isHeader = item.isHeader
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
    guard !selecting, let item = outline.item(atRow: outline.selectedRow) as? SidebarItem else { return }
    if let path = item.path {
      current = path
      currentTag = nil
      didSelect?(path)
    } else if item.tag != nil {
      currentTag = item.title
      didSelectTag?(item.title)
    }
  }

  // MARK: Drag and drop

  func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
    guard let item = item as? SidebarItem, let path = item.path,
      outlineView.parent(forItem: item) as? SidebarItem === favorites
    else { return nil }
    let writer = NSPasteboardItem()
    writer.setString(path, forType: .favorite)
    return writer
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    validateDrop info: any NSDraggingInfo,
    proposedItem item: Any?,
    proposedChildIndex index: Int
  ) -> NSDragOperation {
    guard let favorites else { return [] }
    let target = item as? SidebarItem
    let moving = info.draggingPasteboard.string(forType: .favorite) != nil
    if !moving, index == NSOutlineViewDropOnItemIndex, target?.tag != nil {
      return DropRules.urls(info).isEmpty ? [] : .generic
    }
    if !moving, index == NSOutlineViewDropOnItemIndex, let folder = target?.path {
      return DropRules.operation(for: info, into: folder)
    }
    guard moving || DropRules.urls(info).allSatisfy({ Favorites.canAdd($0.path) }) else { return [] }
    // Between favorites, or on one: the line goes above it.
    if target === favorites, index >= 0 { return moving ? .move : .link }
    guard let target, outlineView.parent(forItem: target) as? SidebarItem === favorites,
      let row = favorites.children.firstIndex(of: target)
    else { return [] }
    outlineView.setDropItem(favorites, dropChildIndex: row)
    return moving ? .move : .link
  }

  func outlineView(
    _ outlineView: NSOutlineView,
    acceptDrop info: any NSDraggingInfo,
    item: Any?,
    childIndex index: Int
  ) -> Bool {
    if let moved = info.draggingPasteboard.string(forType: .favorite) {
      Favorites.add([moved], at: favoritesIndex(index), store)
      return true
    }
    let paths = DropRules.urls(info).map(\.path)
    if index == NSOutlineViewDropOnItemIndex, let color = (item as? SidebarItem)?.tag {
      tag?(paths, color)
      return true
    }
    if index == NSOutlineViewDropOnItemIndex, let folder = (item as? SidebarItem)?.path {
      let operation = DropRules.operation(for: info, into: folder)
      guard !operation.isEmpty else { return false }
      drop?(paths, folder, operation)
      return true
    }
    Favorites.add(paths, at: favoritesIndex(index), store)
    return true
  }

  /// A drop index among the shown favorites, in the stored list, which also holds the hidden ones.
  private func favoritesIndex(_ index: Int) -> Int {
    let shown = favorites?.children ?? []
    let stored = Favorites.paths(store)
    guard index < shown.count, let path = shown[index].path, let at = stored.firstIndex(of: path) else {
      return stored.count
    }
    return at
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

  @objc private func removeFavorite(_ sender: NSMenuItem) {
    if let path = sender.representedObject as? String { Favorites.remove(path, store) }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    guard let item = outline.item(atRow: outline.clickedRow) as? SidebarItem, let path = item.path else { return }
    if outline.parent(forItem: item) as? SidebarItem === favorites {
      let remove = menu.addItem(
        withTitle: String(localized: "Remove from Sidebar", bundle: .module),
        action: #selector(removeFavorite(_:)),
        keyEquivalent: ""
      )
      remove.target = self
      remove.representedObject = path
    }
    guard item.ejectable else { return }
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
