import AppKit
import FuretCore

/// Furet Pro's folder sizes: furet-core measures the folders the list shows in the background,
/// and the rows show each size as it comes, sorted by it when the list is.
extension BrowserController {
  static let folderSizesDidChange = Notification.Name("FuretFolderSizesDidChange")

  /// View > Show Folder Sizes is on, and Furet Pro unlocked.
  var measuresFolders: Bool {
    pro?.unlocked == true && ((try? store.showsFolderSizes()) ?? false)
  }

  /// Starts or stops measuring when the setting or Furet Pro changes.
  @objc func updateFolderSizes() {
    guard measuresFolders != (sizes != nil) else { return }
    sizesPoll?.cancel()
    sizesPoll = nil
    sizes = measuresFolders ? FolderSizes() : nil
    guard let listing, search?.showsResults != true else { return }
    replace(
      with: listing.withSizes(sizes: sizes, key: sortKey, ascending: ascending), select: selectedPaths,
      keepRowViews: true)
  }

  func sizeText(_ entry: Row) -> String {
    guard entry.kind == .dir else { return Format.size(entry.size) }
    if let bytes = entry.folderSize { return Format.size(bytes) }
    return sizes != nil && search?.showsResults != true ? "…" : "--"
  }

  /// Measures the folders shown now that are not known yet.
  func measureShownFolders() {
    guard let sizes, let listing, search?.showsResults != true else { return }
    sizes.show(listing: listing)
    followSizes()
  }

  /// Folders changed on disk, deep down too: they and the folders above them are measured again.
  func foldersChanged(_ paths: [String]) {
    guard let sizes else { return }
    sizes.changed(paths: paths)
    followSizes()
  }

  /// Polls while measures run: sizes show as they come, and a sort by size follows them.
  private func followSizes() {
    guard sizesPoll == nil else { return }
    sizesPoll = Task { [weak self] in
      while true {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, let self, let sizes = self.sizes else { return }
        // Busy first: a measure that ends in between is then counted below.
        let busy = sizes.isBusy()
        if sizes.takeMeasured() > 0 {
          await self.showMeasuredSizes()
          // Folders that changed meanwhile rely on this poll: look again before it ends.
          continue
        }
        if !busy {
          self.sizesPoll = nil
          return
        }
      }
    }
  }

  private func showMeasuredSizes() async {
    guard search?.showsResults != true else { return }
    if sortKey == .size {
      await resort(.size, ascending: ascending, remembering: false)
    } else {
      refillRealizedRows()
    }
  }
}
