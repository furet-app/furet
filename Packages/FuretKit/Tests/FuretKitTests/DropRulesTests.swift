import AppKit
import Testing

@testable import FuretKit

nonisolated struct DropCase: Sendable, CustomTestStringConvertible {
  let label: String
  let sources: [String]
  let target: String
  let mask: NSDragOperation
  let sameVolume: Bool
  let expected: NSDragOperation

  var testDescription: String { label }
}

nonisolated private let pdf = "/Users/me/Downloads/report.pdf"
nonisolated private let docs = "/Users/me/Documents"

@Suite("Finder drop semantics")
struct DropRulesTests {
  @Test(arguments: [
    DropCase(label: "same volume moves", sources: [pdf], target: docs, mask: .every, sameVolume: true, expected: .move),
    DropCase(
      label: "other volume copies", sources: [pdf], target: docs, mask: .every, sameVolume: false, expected: .copy),
    DropCase(label: "Option copies", sources: [pdf], target: docs, mask: .copy, sameVolume: true, expected: .copy),
    DropCase(
      label: "Command moves across volumes", sources: [pdf], target: docs, mask: .generic, sameVolume: false,
      expected: .move),
    DropCase(
      label: "Option+Command makes an alias", sources: [pdf], target: docs, mask: .link, sameVolume: true,
      expected: .link),
    DropCase(
      label: "onto itself does nothing", sources: [docs], target: docs, mask: .every, sameVolume: true, expected: []),
    DropCase(
      label: "into its own subfolder does nothing", sources: [docs], target: docs + "/Old", mask: .every,
      sameVolume: true, expected: []),
    DropCase(
      label: "into its own folder does nothing", sources: [pdf], target: "/Users/me/Downloads", mask: .every,
      sameVolume: true, expected: []),
    DropCase(
      label: "Option in its own folder duplicates", sources: [pdf], target: "/Users/me/Downloads", mask: .copy,
      sameVolume: true, expected: .copy),
    DropCase(
      label: "a sibling with a common prefix is not a subfolder", sources: [docs], target: docs + " 2", mask: .every,
      sameVolume: true, expected: .move),
    DropCase(label: "nothing to drop", sources: [], target: docs, mask: .every, sameVolume: true, expected: []),
  ])
  func operation(_ drop: DropCase) {
    let operation = DropRules.operation(
      sources: drop.sources.map { URL(fileURLWithPath: $0) },
      target: URL(fileURLWithPath: drop.target),
      mask: drop.mask,
      sameVolume: drop.sameVolume
    )
    #expect(operation == drop.expected)
  }
}
