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
    #expect(session.map { $0.tabs.map(\.path) } == [[folder.path, folder.path]])
    #expect(session.first?.selected == 1)
  }

  @Test func restoresWindowsAndTabsAndFallsBackToAnExistingParent() throws {
    let folder = try TempFolder(files: [:], folders: ["a", "b"])
    let (a, b) = (folder.path + "/a", folder.path + "/b")
    let store = try Store.inMemory()
    try store.saveSession(windows: [
      SessionWindow(
        frame: "", tabs: [SessionTab(path: a), SessionTab(path: folder.path + "/gone/deeper")], selected: 1),
      SessionWindow(frame: "", tabs: [SessionTab(path: b)], selected: 0),
    ])
    let app = AppController(options: LaunchOptions(), store: store)

    app.launch()
    defer { closeAll(app) }

    let session = app.session()
    #expect(session.map { $0.tabs.map(\.path) } == [[a, folder.path], [b]])
    #expect(session.map(\.selected) == [1, 0])
  }

  @Test func thePreviewFollowsTheSelectionAndNewWindowsRememberIt() async throws {
    let folder = try TempFolder(files: ["a.txt": 1, "b.txt": 1])
    let store = try Store.inMemory()
    let app = AppController(options: LaunchOptions(directory: folder.path), store: store)
    app.launch()
    defer { closeAll(app) }
    let window = try #require(app.windows.first)
    #expect(!window.showsPreview)

    window.togglePreview(nil)
    #expect(window.showsPreview)
    #expect(try store.showsPreview())
    try await until { window.browser.table.numberOfRows == 2 }
    #expect(window.preview.shown == [folder.path])

    window.browser.table.selectRowIndexes([0], byExtendingSelection: false)
    #expect(window.preview.shown == [folder.path + "/a.txt"])
    window.browser.table.selectRowIndexes([0, 1], byExtendingSelection: false)
    #expect(window.preview.shown == [folder.path + "/a.txt", folder.path + "/b.txt"])

    window.newWindowForTab(nil)
    #expect(app.windows.last?.showsPreview == true)

    // The toolbar's inspector button.
    let split = try #require(app.windows.last?.contentViewController as? NSSplitViewController)
    split.toggleInspector(nil)
    #expect(app.windows.last?.showsPreview == false)
    #expect(try !store.showsPreview())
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
    #expect(try store.session().map { $0.tabs.map(\.path) } == [[folder.path]])
  }

  @Test func twoPanesNeedProAndComeBackWithTheWindow() async throws {
    let folder = try TempFolder(files: [:], folders: ["a"])
    let a = folder.path + "/a"
    let store = try Store.inMemory()
    let app = AppController(options: LaunchOptions(directory: folder.path), store: store)
    app.launch()
    defer { closeAll(app) }
    let window = try #require(app.windows.first)

    window.toggleTwoPanes(nil)
    #expect(window.panes.count == 1)
    NSApp.windows.first { $0.identifier?.rawValue == "pro" || $0.accessibilityIdentifier() == "pro" }?.close()

    app.pro.startTrial()
    window.toggleTwoPanes(nil)
    #expect(window.panes.count == 2)
    try await until { window.panes[1].listing != nil }
    await window.panes[1].navigate(to: a)
    #expect(app.session().first?.tabs == [SessionTab(path: folder.path, second: a)])

    app.saveSession()
    let again = AppController(options: LaunchOptions(), store: store)
    again.launch()
    defer { closeAll(again) }
    let restored = try #require(again.windows.first)
    #expect(restored.panes.map(\.currentDirectory) == [folder.path, a])

    // The trial's 14 days of use go by: one pane again.
    for day in 1...15 { app.pro.recordUse(on: .now + Double(day) * 86_400) }
    #expect(!app.pro.unlocked)
    #expect(window.panes.count == 1)
  }

  @Test func tabGoesToTheOtherPaneAndF5CopiesThere() async throws {
    let folder = try TempFolder(files: ["notes.txt": 3, "todo.txt": 1], folders: ["b"])
    let b = folder.path + "/b"
    let app = AppController(options: LaunchOptions(directory: folder.path), store: try Store.inMemory())
    app.pro.startTrial()
    app.launch()
    defer { closeAll(app) }
    let window = try #require(app.windows.first)
    window.toggleTwoPanes(nil)
    let (left, right) = (window.panes[0], window.panes[1])
    try await until { left.listing != nil && right.listing != nil }
    await right.navigate(to: b)

    #expect(left.focusOtherPane())
    #expect(window.browser === right)
    #expect(window.window?.title == "b")
    #expect(right.focusOtherPane())
    #expect(window.browser === left)

    let notes = try #require((0..<left.table.numberOfRows).first { left.row($0)?.name == "notes.txt" })
    left.table.selectRowIndexes([notes], byExtendingSelection: false)
    left.copyToOtherPane(nil)
    try await until { FileManager.default.fileExists(atPath: b + "/notes.txt") }
    try await until { right.table.numberOfRows == 1 }

    let todo = try #require((0..<left.table.numberOfRows).first { left.row($0)?.name == "todo.txt" })
    left.table.selectRowIndexes([todo], byExtendingSelection: false)
    left.moveToOtherPane(nil)
    try await until { FileManager.default.fileExists(atPath: b + "/todo.txt") }
    #expect(!FileManager.default.fileExists(atPath: folder.path + "/todo.txt"))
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
    #expect(Array(recent.suggestions.prefix(2).map(\.path)) == [folder.path, folder.path + "/projects"])

    let (panel, choices) = await panel(store, typing: "proj")
    #expect(panel.suggestions.first?.path == folder.path + "/projects")
    panel.go(newTab: false)
    #expect(choices.made == [GoToDestination(folder: folder.path + "/projects")])
  }

  @Test func completesATypedPath() async throws {
    let folder = try TempFolder(files: [:], folders: ["projects", "photos"])
    let (panel, _) = await panel(try Store.inMemory(), typing: folder.path + "/ph")
    #expect(panel.suggestions.map(\.path) == [folder.path + "/photos"])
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
