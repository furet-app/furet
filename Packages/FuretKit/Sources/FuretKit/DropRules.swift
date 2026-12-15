import AppKit

/// Finder's drop semantics: move on the same volume, copy across volumes;
/// Option forces a copy, Command a move, Option+Command an alias.
enum DropRules {
  static func urls(_ info: any NSDraggingInfo) -> [URL] {
    let urls = info.draggingPasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    )
    return urls as? [URL] ?? []
  }

  static func operation(for info: any NSDraggingInfo, into target: String) -> NSDragOperation {
    let sources = urls(info)
    let targetURL = URL(fileURLWithPath: target)
    let targetVolume = volume(of: targetURL)
    let sameVolume = targetVolume != nil && sources.allSatisfy { volume(of: $0) == targetVolume }
    return operation(
      sources: sources, target: targetURL, mask: info.draggingSourceOperationMask, sameVolume: sameVolume)
  }

  /// `mask` is what the source allows, narrowed by the modifier keys held.
  static func operation(sources: [URL], target: URL, mask: NSDragOperation, sameVolume: Bool) -> NSDragOperation {
    guard !sources.isEmpty else { return [] }
    let target = target.standardizedFileURL.path
    for source in sources {
      let path = source.standardizedFileURL.path
      if path == target || target.hasPrefix(path + "/") { return [] }
    }
    // Already there: only Option, which duplicates in place.
    if sources.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == target }) {
      return mask == .copy ? .copy : []
    }
    if mask == .copy { return .copy }
    if mask == .link { return .link }
    if mask == .generic { return .move }
    if sameVolume && (mask.contains(.move) || mask.contains(.generic)) { return .move }
    return mask.contains(.copy) ? .copy : []
  }

  private static func volume(of url: URL) -> NSObject? {
    (try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
  }
}
