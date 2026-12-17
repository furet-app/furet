import CoreServices
import Foundation

/// Calls back when the content of one folder changes on disk, or when the folder itself
/// is moved or deleted. Changes deeper down are ignored, except in the folders `inside`.
/// FSEvents coalesces bursts.
final class FolderWatcher {
  enum Change {
    case content
    /// The folder was moved, renamed or deleted.
    case folder
  }

  let path: String
  /// Folders under `path` whose content matters too: the ones expanded in the list.
  var inside: Set<String> = []
  /// Every folder changed under `path`, however deep: folder sizes follow them.
  var changes: (([String]) -> Void)?
  private let handler: (Change) -> Void
  // Only touched in init and deinit, both on the main thread.
  nonisolated(unsafe) private var stream: FSEventStreamRef?

  init(path: String, latency: TimeInterval = 0.15, handler: @escaping (Change) -> Void) {
    self.path = (path as NSString).standardizingPath
    self.handler = handler
    var context = FSEventStreamContext(
      version: 0,
      info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil,
      release: nil,
      copyDescription: nil
    )
    let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
    guard
      let stream = FSEventStreamCreate(
        nil,
        { _, info, count, paths, eventFlags, _ in
          guard let info else { return }
          let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
          let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
          let flags = (0..<count).map { eventFlags[$0] }
          MainActor.assumeIsolated { watcher.received(paths: paths, flags: flags) }
        },
        &context,
        [self.path] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
        latency,
        flags
      )
    else { return }
    FSEventStreamSetDispatchQueue(stream, .main)
    FSEventStreamStart(stream)
    self.stream = stream
  }

  deinit {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
  }

  private func received(paths: [String], flags: [FSEventStreamEventFlags]) {
    var change: Change?
    var changed: [String] = []
    for (path, flag) in zip(paths, flags) {
      if flag & UInt32(kFSEventStreamEventFlagRootChanged) != 0 {
        change = .folder
        break
      }
      let folder = (path as NSString).standardizingPath
      changed.append(folder)
      if folder == self.path || inside.contains(folder) { change = .content }
    }
    if !changed.isEmpty { changes?(changed) }
    if let change { handler(change) }
  }
}
