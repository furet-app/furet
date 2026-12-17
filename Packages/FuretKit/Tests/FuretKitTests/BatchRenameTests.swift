import AppKit
import FuretCore
import Testing

@testable import FuretKit

struct BatchRenameTests {
  @Test func previewsEachNewNameAndRefusesTakenOnes() throws {
    let folder = try TempFolder(files: ["IMG_1.jpg": 1, "IMG_2.jpg": 1, "other.jpg": 1])
    let paths = ["IMG_1.jpg", "IMG_2.jpg"].map { folder.path + "/" + $0 }
    var renamed: [String] = []
    let sheet = BatchRenameController(paths: paths) { renamed = $0 }
    #expect(!sheet.canRename)

    sheet.find.stringValue = "IMG_"
    sheet.replacement.stringValue = "Trip "
    sheet.update()
    #expect(sheet.preview.names == ["Trip 1.jpg", "Trip 2.jpg"])
    #expect(sheet.canRename)

    sheet.find.stringValue = "IMG_1"
    sheet.replacement.stringValue = "other"
    sheet.update()
    #expect(sheet.preview.problems == [.taken, nil])
    #expect(!sheet.canRename && !sheet.summary.stringValue.isEmpty)

    sheet.modes.selectItem(at: BatchRenameController.Mode.format.rawValue)
    sheet.name.stringValue = "Trip "
    sheet.start.stringValue = "9"
    sheet.pad.state = .on
    sheet.update()
    #expect(sheet.preview.names == ["Trip 09.jpg", "Trip 10.jpg"])
    sheet.confirm()
    #expect(renamed == ["Trip 09.jpg", "Trip 10.jpg"])
  }

  @Test func severalItemsOpenTheSheetOnlyWithPro() async throws {
    let folder = try TempFolder(files: ["a.txt": 1, "b.txt": 1])
    let store = try Store.inMemory()
    let app = AppController(options: LaunchOptions(directory: folder.path), store: store)
    app.launch()
    defer { for window in app.windows { window.close() } }
    let browser = try #require(app.windows.first?.browser)
    while browser.listing == nil { try await Task.sleep(for: .milliseconds(10)) }
    browser.table.selectAll(nil)

    browser.renameSelection(nil)
    #expect(browser.batchRename == nil)
    NSApp.windows.first { $0.accessibilityIdentifier() == "pro" }?.close()

    app.pro.startTrial()
    browser.renameSelection(nil)
    let sheet = try #require(browser.batchRename)
    sheet.cancel(nil)
  }
}
