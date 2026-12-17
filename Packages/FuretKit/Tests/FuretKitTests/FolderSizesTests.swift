import Foundation
import FuretCore
import Testing

@testable import FuretKit

struct FolderSizesTests {
  private func until(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(condition())
  }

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
    #expect(browser.row(0).map(browser.sizeText) == "--")

    pro.startTrial()
    try await until { browser.sizesPoll == nil && browser.row(0)?.folderSize != nil }
    let names = (0..<browser.table.numberOfRows).compactMap { browser.row($0)?.name }
    #expect(names == ["big", "small", "file"])
    #expect(browser.row(0)?.folderSize == 50)

    try Data(count: 100).write(to: URL(fileURLWithPath: folder.path + "/small/b"))
    try await until { browser.row(0)?.name == "small" }
    #expect(browser.row(0)?.folderSize == 105)
  }
}
