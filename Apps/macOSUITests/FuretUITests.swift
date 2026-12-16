import XCTest

/// Real clicks and keys on the Debug app, in a throwaway folder with an in-memory store.
final class FuretUITests: XCTestCase {
  @MainActor private var folder: URL!
  @MainActor private var app: XCUIApplication!

  @MainActor override func setUp() async throws {
    continueAfterFailure = false
    folder = FileManager.default.temporaryDirectory.appending(path: "furet-ui-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: folder.appending(path: "inner/deeper"),
      withIntermediateDirectories: true
    )
    try Data().write(to: folder.appending(path: "notes.txt"))
    app = XCUIApplication()
    app.launchEnvironment = ["FURET_DIR": folder.path, "FURET_STATE": "memory"]
    app.launch()
    XCTAssertTrue(files.staticTexts["notes.txt"].waitForExistence(timeout: 10))
  }

  @MainActor override func tearDown() async throws {
    app.terminate()
    try? FileManager.default.removeItem(at: folder)
  }

  @MainActor private var files: XCUIElement { app.tables["files"] }

  @MainActor func testDoubleClickOpensAFolderAndBackReturns() {
    files.staticTexts["inner"].doubleClick()
    XCTAssertTrue(files.staticTexts["deeper"].waitForExistence(timeout: 5))

    app.typeKey("[", modifierFlags: .command)

    XCTAssertTrue(files.staticTexts["notes.txt"].waitForExistence(timeout: 5))
  }

  @MainActor func testNewTabShowsTheSameFolder() {
    app.typeKey("t", modifierFlags: .command)

    let twoTabs = NSPredicate(format: "count == 2")
    expectation(for: twoTabs, evaluatedWith: app.windows.firstMatch.tabs)
    waitForExpectations(timeout: 5)
    XCTAssertTrue(files.staticTexts["notes.txt"].exists)
  }

  @MainActor func testGoToFolderOpensATypedPath() {
    app.typeKey("g", modifierFlags: [.command, .shift])
    let field = app.textFields["goToFolder"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))

    // typeText drops every "c" under some keyboard layouts (US International PC), and paths have them.
    let pasteboard = NSPasteboard.general
    let saved = pasteboard.string(forType: .string)
    pasteboard.clearContents()
    pasteboard.setString(folder.appending(path: "inner").path, forType: .string)
    field.typeKey("v", modifierFlags: .command)
    pasteboard.clearContents()
    if let saved { pasteboard.setString(saved, forType: .string) }
    field.typeKey(.return, modifierFlags: [])

    XCTAssertTrue(files.staticTexts["deeper"].waitForExistence(timeout: 5))
  }

  @MainActor func testSearchFindsItemsDeepInsideTheFolder() {
    app.typeKey("f", modifierFlags: .command)

    app.searchFields["search"].typeText("deeper")

    XCTAssertTrue(files.staticTexts["deeper"].waitForExistence(timeout: 5))
    XCTAssertFalse(files.staticTexts["notes.txt"].exists)
  }

  @MainActor func testArrowsAndTheTriangleShowAFolderContentInline() {
    files.staticTexts["inner"].click()
    app.typeKey(.rightArrow, modifierFlags: [])
    XCTAssertTrue(files.staticTexts["deeper"].waitForExistence(timeout: 5))

    app.typeKey(.leftArrow, modifierFlags: [])
    XCTAssertTrue(files.staticTexts["deeper"].waitForNonExistence(timeout: 5))

    files.disclosureTriangles["Show Content"].firstMatch.click()
    XCTAssertTrue(files.staticTexts["deeper"].waitForExistence(timeout: 5))
    XCTAssertTrue(files.staticTexts["notes.txt"].exists)
  }

  @MainActor func testGetInfoMeasuresTheSelection() {
    files.staticTexts["inner"].click()
    app.typeKey("i", modifierFlags: .command)

    let info = app.windows["inner Info"]
    XCTAssertTrue(info.waitForExistence(timeout: 5))
    let size = info.staticTexts["size"]
    let measured = NSPredicate(format: "value ENDSWITH %@", "for 1 item")
    expectation(for: measured, evaluatedWith: size)
    waitForExpectations(timeout: 5)
  }
}
