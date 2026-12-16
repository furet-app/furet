import Foundation

/// Mounted volumes Furet offers to eject.
enum Volumes {
  /// Removable and external disks, disk images and network shares; never the startup disk.
  static func isEjectable(_ path: String) -> Bool {
    let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
      .isVolumeKey, .volumeIsRootFileSystemKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
      .volumeIsInternalKey, .volumeIsLocalKey,
    ])
    guard let values, values.isVolume == true, values.volumeIsRootFileSystem != true else { return false }
    return values.volumeIsEjectable == true || values.volumeIsRemovable == true || values.volumeIsInternal == false
      || values.volumeIsLocal == false
  }

  /// Unmounts the volume and, for a disk, ejects every volume on it, like Finder.
  static func eject(_ path: String) async throws {
    try await FileManager.default.unmountVolume(at: URL(fileURLWithPath: path), options: [.allPartitionsAndEjectDisk])
  }
}
