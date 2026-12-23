import AppKit
import FuretCore

/// The sidebar's favorite folders, shared by every window: Finder's own until the user changes them.
@MainActor
enum Favorites {
  static let didChange = Notification.Name("FuretFavoritesDidChange")

  static func paths(_ store: Store) -> [String] {
    ((try? store.favorites()) ?? nil) ?? Place.allCases.map(\.path)
  }

  /// Adds the folders at `index`, or at the end; one already there moves instead.
  static func add(_ folders: [String], at index: Int? = nil, _ store: Store) {
    var paths = paths(store)
    var index = index ?? paths.count
    for folder in folders {
      if let old = paths.firstIndex(of: folder) {
        paths.remove(at: old)
        if old < index { index -= 1 }
      }
      paths.insert(folder, at: min(index, paths.count))
      index += 1
    }
    save(paths, store)
  }

  static func remove(_ folder: String, _ store: Store) {
    save(paths(store).filter { $0 != folder }, store)
  }

  /// Folders only: an app or a document in the sidebar would not open in Furet.
  static func canAdd(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
      && !NSWorkspace.shared.isFilePackage(atPath: path)
  }

  private static func save(_ paths: [String], _ store: Store) {
    do {
      try store.setFavorites(paths: paths)
    } catch {
      log.error("cannot save the favorites: \(FileOperations.message(error), privacy: .public)")
    }
    NotificationCenter.default.post(name: didChange, object: nil)
  }
}
