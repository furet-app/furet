import AppKit
import FuretCore
import Testing

@testable import FuretKit

/// A throwaway folder: files with a given size in bytes, and subfolders.
final class TempFolder {
  let path: String

  init(files: [String: Int], folders: [String] = []) throws {
    path =
      FileManager.default.temporaryDirectory
      .appendingPathComponent("furet-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    for (name, size) in files {
      try Data(count: size).write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
    }
    for name in folders {
      try FileManager.default.createDirectory(atPath: path + "/" + name, withIntermediateDirectories: false)
    }
  }

  deinit { try? FileManager.default.removeItem(atPath: path) }
}

/// Waits for a condition that file events or background work make true, 15 s at least before it
/// fails. Counts turns, not time: a CI runner can hold the main thread longer than that.
func until(
  _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async throws {
  var turns = 750
  while !condition() && turns > 0 {
    try await Task.sleep(for: .milliseconds(20))
    turns -= 1
  }
  #expect(condition(), sourceLocation: sourceLocation)
}

struct BrowserControllerTests {
  private func browser(_ folder: TempFolder) async throws -> BrowserController {
    let browser = BrowserController(options: LaunchOptions(directory: folder.path), store: try Store.inMemory())
    _ = browser.view
    await browser.load(folder.path)
    return browser
  }

  private func names(_ browser: BrowserController) -> [String] {
    (0..<browser.table.numberOfRows).compactMap { browser.row($0)?.name }
  }

  @Test func showsFolderContentInlineAndKeepsItOnReload() async throws {
    let folder = try TempFolder(files: ["z.txt": 1], folders: ["src", "src/core"])
    try Data().write(to: URL(fileURLWithPath: folder.path + "/src/main.rs"))
    let browser = try await browser(folder)

    await browser.setExpanded([folder.path + "/src"], true)
    #expect(names(browser) == ["src", "core", "main.rs", "z.txt"])
    #expect(browser.row(0)?.expanded == true && browser.row(1)?.depth == 1)
    #expect(browser.statusLabel.stringValue.hasPrefix("2 items"))

    try Data().write(to: URL(fileURLWithPath: folder.path + "/src/new.txt"))
    browser.requestReload()
    await browser.settled()
    #expect(names(browser) == ["src", "core", "main.rs", "new.txt", "z.txt"])

    browser.table.selectRowIndexes([2], byExtendingSelection: false)
    await browser.setExpanded([folder.path + "/src"], false)
    #expect(names(browser) == ["src", "z.txt"])
    #expect(browser.selectedPaths == [folder.path + "/src"])
  }

  @Test func leftArrowInsideAFolderSelectsIt() async throws {
    let folder = try TempFolder(files: [:], folders: ["src", "src/core"])
    let browser = try await browser(folder)
    await browser.setExpanded([folder.path + "/src"], true)
    browser.table.selectRowIndexes([1], byExtendingSelection: false)

    browser.collapseSelection()

    #expect(browser.selectedPaths == [folder.path + "/src"])
    #expect(names(browser) == ["src", "core"])
  }

  @Test func listsFoldersFirstThenNaturalOrder() async throws {
    let folder = try TempFolder(files: ["file10.txt": 1, "file2.txt": 1], folders: ["zeta"])
    let browser = try await browser(folder)
    #expect(names(browser) == ["zeta", "file2.txt", "file10.txt"])
  }

  @Test func sortKeepsTheSelection() async throws {
    let folder = try TempFolder(files: ["a.txt": 5, "b.txt": 1, "c.txt": 3], folders: ["sub"])
    let browser = try await browser(folder)
    browser.table.selectRowIndexes([1, 3], byExtendingSelection: false)
    let selected = browser.selectedPaths
    #expect(selected.map { ($0 as NSString).lastPathComponent } == ["a.txt", "c.txt"])

    await browser.resort(.size, ascending: false)

    #expect(names(browser) == ["a.txt", "c.txt", "b.txt", "sub"])
    #expect(browser.selectedPaths == selected)
    #expect(browser.table.selectedRowIndexes == [0, 1])
  }

  @Test func dateAddedShowsWhenSortedByItOrPickedInTheHeader() async throws {
    let folder = try TempFolder(files: ["a.txt": 1, "b.txt": 1], folders: [])
    let browser = try await browser(folder)
    let added = try #require(browser.table.tableColumn(withIdentifier: .init(Column.added.rawValue)))
    #expect(added.isHidden)
    #expect(browser.row(0)?.added != nil)

    await browser.resort(.added, ascending: false)
    #expect(!added.isHidden)
    await browser.resort(.name, ascending: true)
    #expect(added.isHidden)

    let menu = try #require(browser.table.headerView?.menu)
    browser.menuNeedsUpdate(menu)
    #expect(menu.items.map(\.title) == Column.optional.map(\.title))
    let item = try #require(menu.items.first { $0.representedObject as? String == Column.added.rawValue })
    browser.toggleColumn(item)
    #expect(!added.isHidden)
    #expect(try browser.store.hiddenColumns().isEmpty)
  }

  @Test func goingUpSelectsTheFolderWeCameFrom() async throws {
    let folder = try TempFolder(files: ["a.txt": 1], folders: ["inner", "other"])
    let browser = try await browser(folder)
    let inner = folder.path + "/inner"
    await browser.load(inner)
    #expect(browser.table.numberOfRows == 0)

    await browser.load(folder.path, select: inner)

    #expect(browser.selectedPaths.map { ($0 as NSString).lastPathComponent } == ["inner"])
  }

  @Test func eachFolderKeepsItsSort() async throws {
    let folder = try TempFolder(files: ["a.txt": 5, "b.txt": 1], folders: ["inner"])
    try Data(count: 1).write(to: URL(fileURLWithPath: folder.path + "/inner/z.txt"))
    let browser = try await browser(folder)
    await browser.resort(.size, ascending: false)

    await browser.load(folder.path + "/inner")
    #expect(browser.sortKey == .name && browser.ascending)
    #expect(browser.table.sortDescriptors.first?.key == Column.name.rawValue)

    await browser.load(folder.path)
    #expect(browser.sortKey == .size && !browser.ascending)
    #expect(browser.table.sortDescriptors.first?.key == Column.size.rawValue)
    #expect(names(browser) == ["a.txt", "b.txt", "inner"])
  }

  @Test func aReloadAndASortAtOnceBothShow() async throws {
    let folder = try TempFolder(files: ["a": 1])
    let browser = try await browser(folder)
    for round in 2...30 {
      let name = "f\(round)"
      try Data(count: round).write(to: URL(fileURLWithPath: folder.path + "/" + name))
      browser.requestReload()
      let ascending = round.isMultiple(of: 2)
      await browser.resort(.size, ascending: ascending)
      await browser.settled()
      #expect(browser.table.numberOfRows == round)
      #expect(browser.row(ascending ? round - 1 : 0)?.name == name)
    }
  }

  @Test func theDefaultSortAppliesToFoldersWithoutTheirOwn() async throws {
    let folder = try TempFolder(files: ["a.txt": 1], folders: ["inner"])
    let browser = try await browser(folder)
    await browser.resort(.kind, ascending: true)
    browser.useSortAsDefault()

    await browser.load(folder.path + "/inner")

    #expect(browser.sortKey == .kind)
  }
}

struct StateFileTests {
  @Test func createsItsFolderAndRemembersAcrossLaunches() throws {
    let folder = try TempFolder(files: [:])
    let options = LaunchOptions(directory: folder.path, stateFile: folder.path + "/Furet/state.sqlite")
    try options.openStore().setFolderSort(dir: "/a", sort: FolderSort(key: .size, ascending: false))

    let reopened = options.openStore()

    #expect(try reopened.folderSort(dir: "/a") == FolderSort(key: .size, ascending: false))
  }
}

struct SearchTests {
  private func browser(_ folder: TempFolder) async throws -> BrowserController {
    let browser = BrowserController(options: LaunchOptions(directory: folder.path), store: try Store.inMemory())
    _ = browser.view
    await browser.navigate(to: folder.path)
    return browser
  }

  private func names(_ browser: BrowserController) -> [String] {
    (0..<browser.table.numberOfRows).compactMap { browser.row($0)?.name }
  }

  /// Waits until the search stops following its walk and the files it reads, then shows its
  /// results: a refresh of that follow-up could otherwise land after the test's own.
  private func settle(_ browser: BrowserController) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while browser.search?.poll != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    await browser.refreshResults()
  }

  /// Types `query` once the walk is over, so results don't depend on its timing.
  private func search(_ browser: BrowserController, _ query: String) async {
    await browser.setSearchQuery(String(query.prefix(1)))
    browser.search?.core?.wait()
    await browser.setSearchQuery(query)
  }

  @Test func findsItemsDeepInsideTheFolder() async throws {
    let folder = try TempFolder(files: ["notes.txt": 1], folders: ["inner", "inner/deeper"])
    try Data().write(to: URL(fileURLWithPath: folder.path + "/inner/deeper/report.pdf"))
    let browser = try await browser(folder)

    await search(browser, "report")

    #expect(names(browser) == ["report.pdf"])
    #expect(browser.search?.showsResults == true)
    let folderColumn = browser.table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("folder"))
    #expect(folderColumn?.isHidden == false)
    #expect(Format.folder(of: folder.path + "/inner/deeper/report.pdf", under: folder.path) == "inner/deeper")
  }

  @Test func clearingTheQueryShowsTheFolderAgain() async throws {
    let folder = try TempFolder(files: ["a.txt": 1, "b.txt": 1], folders: ["inner"])
    let browser = try await browser(folder)
    await search(browser, "b")
    #expect(names(browser) == ["b.txt"])

    await browser.setSearchQuery("")

    #expect(names(browser) == ["inner", "a.txt", "b.txt"])
    #expect(browser.table.sortDescriptors.first?.key == "name")
    #expect(browser.search != nil)
  }

  @Test func sortingResultsDoesNotChangeTheFolderSort() async throws {
    let folder = try TempFolder(files: ["a1.txt": 1, "a2.txt": 5], folders: [])
    let browser = try await browser(folder)
    await search(browser, "a")
    await browser.resort(.size, ascending: false)
    #expect(names(browser) == ["a2.txt", "a1.txt"])

    await browser.setSearchQuery("")

    #expect(browser.sortKey == .name)
    #expect(try browser.store.folderSort(dir: folder.path) == FolderSort(key: .name, ascending: true))
  }

  @Test func sortingWhileResultsRefreshKeepsTheSort() async throws {
    let folder = try TempFolder(files: ["a1.txt": 1, "a2.txt": 5], folders: [])
    let browser = try await browser(folder)
    await search(browser, "a")
    try await settle(browser)
    let session = try #require(browser.search)

    // Started with the results still ranked, and done around the sort.
    let generation = session.generation
    let refresh = Task { await browser.refreshResults() }
    while session.generation == generation { await Task.yield() }
    await browser.resort(.size, ascending: false)
    await refresh.value

    #expect(names(browser) == ["a2.txt", "a1.txt"])
  }

  @Test func leavingTheFolderEndsTheSearch() async throws {
    let folder = try TempFolder(files: ["a.txt": 1], folders: ["inner"])
    let browser = try await browser(folder)
    await search(browser, "a")

    await browser.navigate(to: folder.path + "/inner")

    #expect(browser.search == nil)
    #expect(browser.table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("folder"))?.isHidden == true)
  }

  @Test func searchesTheTextInsideFiles() async throws {
    let folder = try TempFolder(files: [:], folders: ["inner"])
    try "Buy milk".write(toFile: folder.path + "/inner/todo.md", atomically: true, encoding: .utf8)
    try "nothing".write(toFile: folder.path + "/milk notes.txt", atomically: true, encoding: .utf8)
    let browser = try await browser(folder)
    browser.searchMode = .contents
    let menu = browser.searchMenu()
    for item in menu.items { _ = browser.validateUserInterfaceItem(item) }
    #expect(menu.items.map(\.state) == [.off, .on])

    await search(browser, "MILK")
    try #require(browser.search?.contents).wait()
    try await settle(browser)

    #expect(names(browser) == ["todo.md"])
    #expect(browser.statusLabel.stringValue.contains("“MILK”"))

    browser.searchMode = .names
    await browser.setSearchQuery("milk")
    #expect(names(browser) == ["milk notes.txt"])
    #expect(browser.search?.contents == nil)

    await browser.navigate(to: folder.path + "/inner")
    #expect(browser.searchMode == .names)
  }

  @Test func searchingContentsNeedsPro() async throws {
    let folder = try TempFolder(files: ["a.txt": 1], folders: [])
    let browser = try await browser(folder)
    browser.findInContents(nil)
    #expect(browser.searchMode == .names)
  }
}
