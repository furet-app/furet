import AppKit
import Testing

@testable import FuretKit

struct TagsTests {
  @Test func thePaletteChecksWhatEveryItemHasAndReportsEachToggle() throws {
    var toggled: [String] = []
    let item = Tags.paletteItem(for: [[6, 4], [6]]) { toggled.append("\($0) \($1)") }
    let menu = try #require(item.submenu)
    #expect(menu.items.map(\.title) == Tags.palette.map(Tags.name))
    let state = { (label: UInt8) in menu.items[Tags.palette.firstIndex(of: label)!].state }
    #expect(state(6) == .on && state(4) == .mixed && state(7) == .off)

    menu.performActionForItem(at: Tags.palette.firstIndex(of: 4)!)
    menu.performActionForItem(at: Tags.palette.firstIndex(of: 6)!)
    #expect(toggled == ["4 true", "6 false"])
  }

  @Test func dotsShowThreeColorsAtMost() {
    let one = Tags.dots([6])
    let three = Tags.dots([6, 4, 2, 1])
    #expect(three.size.width > one.size.width && one.size.height == three.size.height)
    #expect(Tags.dots([6, 4, 2]) === three)
  }

  @Test(arguments: [
    ("tag:Red", ["Red"], ""),
    ("report TAG:red  2024", ["red"], "report 2024"),
    ("tag:\"Projet été\" tag:Blue notes", ["Projet été", "Blue"], "notes"),
    ("tag:\"Projet", ["Projet"], ""),
    ("tag: notes", [], "notes"),
    ("hashtag:x", [], "hashtag:x"),
  ])
  func queriesSplitTheirTagsFromTheirWords(query: String, tags: [String], text: String) {
    let parsed = TagQuery(query)
    #expect(parsed.tags == tags && parsed.text == text)
  }

  @Test func aTagWithSpacesIsQuoted() {
    #expect(TagQuery.token("Red") == "tag:Red")
    #expect(TagQuery(TagQuery.token("Projet été")).tags == ["Projet été"])
  }

  @Test func resultsOfTheWholeMacShowTheirFolderFromHome() {
    let home = NSHomeDirectory()
    #expect(Format.folder(of: home + "/Documents/a.txt", under: "/") == "~/Documents")
    #expect(Format.folder(of: "/Volumes/Disk/a.txt", under: "/") == "/Volumes/Disk")
  }
}
