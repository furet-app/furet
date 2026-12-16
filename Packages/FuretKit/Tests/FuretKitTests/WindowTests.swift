import AppKit
import FuretCore
import Testing

@testable import FuretKit

struct WindowTests {
  private func closeAll(_ app: AppController) {
    for controller in app.windows { controller.close() }
  }

  @Test func aNewTabShowsTheSameFolderNextToTheWindow() throws {
    let folder = try TempFolder(files: [:])
    let app = AppController(options: LaunchOptions(directory: folder.path), store: try Store.inMemory())
    app.launch()
    defer { closeAll(app) }
    let first = try #require(app.windows.first)

    first.newWindowForTab(nil)

    #expect(app.windows.map(\.directory) == [folder.path, folder.path])
    #expect(first.window?.tabGroup?.windows.count == 2)
    let session = app.session()
    #expect(session.map(\.tabs) == [[folder.path, folder.path]])
    #expect(session.first?.selected == 1)
  }

  @Test func restoresWindowsAndTabsAndFallsBackToAnExistingParent() throws {
    let folder = try TempFolder(files: [:], folders: ["a", "b"])
    let (a, b) = (folder.path + "/a", folder.path + "/b")
    let store = try Store.inMemory()
    try store.saveSession(windows: [
      SessionWindow(frame: "", tabs: [a, folder.path + "/gone/deeper"], selected: 1),
      SessionWindow(frame: "", tabs: [b], selected: 0),
    ])
    let app = AppController(options: LaunchOptions(), store: store)

    app.launch()
    defer { closeAll(app) }

    let session = app.session()
    #expect(session.map(\.tabs) == [[a, folder.path], [b]])
    #expect(session.map(\.selected) == [1, 0])
  }

  @Test func closingATabForgetsIt() throws {
    let folder = try TempFolder(files: [:])
    let store = try Store.inMemory()
    let app = AppController(options: LaunchOptions(directory: folder.path), store: store)
    app.launch()
    defer { closeAll(app) }
    let first = try #require(app.windows.first)
    first.newWindowForTab(nil)

    app.windows[1].close()
    app.saveSession()

    #expect(app.windows.count == 1)
    #expect(try store.session().map(\.tabs) == [[folder.path]])
  }
}

struct GoToFolderTests {
  private final class Choices {
    var made: [GoToDestination] = []
  }

  private func panel(_ store: Store, typing query: String) async -> (GoToFolderController, Choices) {
    let choices = Choices()
    let panel = GoToFolderController(store: store, here: nil) { destination, _ in choices.made.append(destination) }
    panel.field.stringValue = query
    await panel.update()
    return (panel, choices)
  }

  @Test func suggestsVisitedFoldersAndGoesToTheSelectedOne() async throws {
    let folder = try TempFolder(files: [:], folders: ["projects", "photos"])
    let store = try Store.inMemory()
    let browser = BrowserController(options: LaunchOptions(), store: store)
    _ = browser.view
    await browser.navigate(to: folder.path + "/projects")
    await browser.navigate(to: folder.path)

    let (recent, _) = await panel(store, typing: "")
    #expect(Array(recent.suggestions.prefix(2)) == [folder.path, folder.path + "/projects"])

    let (panel, choices) = await panel(store, typing: "proj")
    #expect(panel.suggestions.first == folder.path + "/projects")
    panel.go(newTab: false)
    #expect(choices.made == [GoToDestination(folder: folder.path + "/projects")])
  }

  @Test func completesATypedPath() async throws {
    let folder = try TempFolder(files: [:], folders: ["projects", "photos"])
    let (panel, _) = await panel(try Store.inMemory(), typing: folder.path + "/ph")
    #expect(panel.suggestions == [folder.path + "/photos"])
  }

  @Test func returnBeforeTheSuggestionsCatchUpWaitsForThem() async throws {
    let folder = try TempFolder(files: [:], folders: ["projects", "photos"])
    let (panel, choices) = await panel(try Store.inMemory(), typing: folder.path + "/pro")
    panel.field.stringValue = folder.path + "/ph"

    panel.go(newTab: false)
    #expect(choices.made.isEmpty)

    await panel.update()
    #expect(choices.made == [GoToDestination(folder: folder.path + "/photos")])
  }

  @Test func aTypedFileOpensItsFolderAndSelectsIt() async throws {
    let folder = try TempFolder(files: ["notes.txt": 1])
    let (panel, choices) = await panel(try Store.inMemory(), typing: folder.path + "/notes.txt")
    panel.go(newTab: false)
    #expect(choices.made == [GoToDestination(folder: folder.path, file: folder.path + "/notes.txt")])
  }
}
