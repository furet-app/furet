import Foundation
import FuretCore
import Testing

@testable import FuretKit

struct FolderSizesTests {
  @Test func foldersShowWhatTheyHoldOnceProIsUnlockedAndFollowChanges() async throws {
    let folder = try TempFolder(files: ["file": 20], folders: ["big", "small"])
    try Data(count: 50).write(to: URL(fileURLWithPath: folder.path + "/big/a"))
    try Data(count: 5).write(to: URL(fileURLWithPath: folder.path + "/small/a"))
    let store = try Store.inMemory()
    try store.setShowsFolderSizes(shows: true)
    let pro = ProController(store: store, released: nil)
    let browser = BrowserController(options: LaunchOptions(directory: folder.path), store: store, pro: pro)
    _ = browser.view
    await browser.navigate(to: folder.path)
    await browser.resort(.size, ascending: false)
    #expect(browser.sizes == nil)
    #expect(browser.row(1).map(browser.sizeText) == "--")

    pro.startTrial()
    try await until { browser.sizesPoll == nil && browser.row(0)?.folderSize != nil }
    let names = (0..<browser.table.numberOfRows).compactMap { browser.row($0)?.name }
    #expect(names == ["big", "file", "small"])
    #expect(browser.row(0)?.folderSize == 50)

    try Data(count: 100).write(to: URL(fileURLWithPath: folder.path + "/small/b"))
    try await until { browser.row(0)?.name == "small" }
    #expect(browser.row(0)?.folderSize == 105)
  }

  @Test func aChangeWhileSizesAreShownIsMeasuredToo() async throws {
    let folder = try TempFolder(files: [:], folders: ["big", "small"])
    try Data(count: 50).write(to: URL(fileURLWithPath: folder.path + "/big/a"))
    let store = try Store.inMemory()
    try store.setShowsFolderSizes(shows: true)
    let pro = ProController(store: store, released: nil)
    let browser = BrowserController(options: LaunchOptions(directory: folder.path), store: store, pro: pro)
    _ = browser.view
    await browser.navigate(to: folder.path)
    await browser.resort(.size, ascending: false)
    // Only the change made below: file events would hide a lost one.
    browser.watcher?.changes = nil
    var changed = false
    browser.selectionDidChange = { [weak browser] in
      guard let browser, !changed, browser.sizesPoll != nil, browser.row(0)?.folderSize == 50 else { return }
      changed = true
      try? Data(count: 100).write(to: URL(fileURLWithPath: folder.path + "/small/b"))
      browser.foldersChanged([folder.path + "/small"])
    }

    pro.startTrial()

    try await until { browser.row(0)?.folderSize == 100 }
    #expect(changed)
    #expect(browser.row(0)?.name == "small")
  }
}
