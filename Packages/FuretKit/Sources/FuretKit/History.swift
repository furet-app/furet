/// Back and forward between folders, like a browser.
struct History: Equatable {
  private(set) var back: [String] = []
  private(set) var forward: [String] = []
  private(set) var current: String?

  var canGoBack: Bool { !back.isEmpty }
  var canGoForward: Bool { !forward.isEmpty }

  /// A new folder: forward history is dropped.
  mutating func visit(_ dir: String) {
    guard dir != current else { return }
    if let current { back.append(current) }
    forward.removeAll()
    current = dir
  }

  mutating func goBack() {
    guard let previous = back.popLast() else { return }
    if let current { forward.append(current) }
    current = previous
  }

  mutating func goForward() {
    guard let next = forward.popLast() else { return }
    if let current { back.append(current) }
    current = next
  }
}
