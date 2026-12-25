import AppKit

/// A search query split into its `tag:` words and the rest. A name with spaces is quoted:
/// `tag:"Projet été"`.
nonisolated struct TagQuery: Equatable {
  var tags: [String] = []
  var text = ""

  init(_ query: String) {
    var words: [Substring] = []
    var rest = query[...]
    while let start = rest.firstIndex(where: { !$0.isWhitespace }) {
      rest = rest[start...]
      if rest.lowercased().hasPrefix("tag:") {
        rest = rest.dropFirst(4)
        let name: Substring
        if rest.first == "\"" {
          rest = rest.dropFirst()
          let end = rest.firstIndex(of: "\"") ?? rest.endIndex
          name = rest[..<end]
          rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[end...]
        } else {
          let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
          name = rest[..<end]
          rest = rest[end...]
        }
        // "tag:" alone is a tag being typed: it narrows nothing yet.
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { tags.append(trimmed) }
      } else {
        let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
        words.append(rest[..<end])
        rest = rest[end...]
      }
    }
    text = words.joined(separator: " ")
  }

  /// What the search field shows for one tag.
  static func token(_ name: String) -> String {
    name.contains(where: \.isWhitespace) ? "tag:\"\(name)\"" : "tag:\(name)"
  }
}

/// The items with every one of `tags` under `scope`, the whole Mac for "/", as Spotlight finds
/// them, and as they change: Finder's tag views work the same way, so items in folders Spotlight
/// leaves out are not found.
final class TagSearch: NSObject {
  let tags: [String]
  private let query = NSMetadataQuery()
  /// Spotlight went through its index once; it keeps reporting changes after.
  private(set) var isDone = false
  /// New items, gone ones, or the first pass done.
  var didChange: () -> Void = {}

  init(tags: [String], scope: String) {
    self.tags = tags
    super.init()
    let predicates = tags.map { NSPredicate(format: "%K ==[cd] %@", "kMDItemUserTags", $0) }
    // Spotlight throws on an "and" of one predicate.
    query.predicate =
      predicates.count == 1 ? predicates[0] : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    query.searchScopes = scope == "/" ? [NSMetadataQueryLocalComputerScope] : [URL(fileURLWithPath: scope)]
    query.notificationBatchingInterval = 0.2
    let center = NotificationCenter.default
    for name in [
      NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryGatheringProgress,
      .NSMetadataQueryDidUpdate,
    ] {
      center.addObserver(self, selector: #selector(changed(_:)), name: name, object: query)
    }
    query.start()
  }

  var paths: [String] {
    query.disableUpdates()
    defer { query.enableUpdates() }
    return (0..<query.resultCount).compactMap {
      (query.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String
    }
  }

  /// Stops following Spotlight. Every owner calls it before dropping the search.
  func stop() {
    query.stop()
    isDone = true
  }

  @objc private func changed(_ notification: Notification) {
    if notification.name == .NSMetadataQueryDidFinishGathering { isDone = true }
    didChange()
  }
}
