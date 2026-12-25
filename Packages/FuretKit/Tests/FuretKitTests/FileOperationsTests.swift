import Foundation
import FuretCore
import Testing

@testable import FuretKit

/// Operations in a throwaway folder, with a fake Trash inside it.
struct FileOperationsTests {
  let folder: TempFolder
  let operations: FileOperations
  let undo = UndoManager()
  let changes = Changes()

  final class Changes {
    var selected: [[String]] = []
    var failures: [String] = []
  }

  init() throws {
    folder = try TempFolder(files: ["a.txt": 3, "b.txt": 1], folders: ["dest", "trash"])
    operations = FileOperations(undoManager: undo)
    let trash = folder.path + "/trash"
    operations.trashItem = { url in
      let landed = URL(fileURLWithPath: trash).appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
      try FileManager.default.moveItem(at: url, to: landed)
      return landed
    }
    operations.didChange = { [changes] in changes.selected.append($0) }
    operations.didFail = { [changes] in changes.failures.append($0) }
  }

  private func exists(_ name: String) -> Bool {
    FileManager.default.fileExists(atPath: folder.path + "/" + name)
  }

  private func trashCount() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: folder.path + "/trash").count
  }

  /// The archive's entries, without the resource forks ditto keeps aside.
  private func zipped(_ archive: String) throws -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
    process.arguments = ["-1", archive]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return text.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("__MACOSX") }.sorted()
  }

  @Test func compressZipsNextToTheItemsAndUndoTrashesTheArchive() async throws {
    let one = try #require(await operations.compress([folder.path + "/a.txt"]))
    #expect(one == folder.path + "/a.txt.zip")
    #expect(try zipped(one) == ["a.txt"])

    let both = try #require(await operations.compress([folder.path + "/a.txt", folder.path + "/b.txt"]))
    #expect(both == folder.path + "/Archive.zip")
    #expect(try zipped(both) == ["a.txt", "b.txt"])
    #expect(changes.selected.last == [both])
    #expect(undo.undoActionName == "Compress")

    undo.undo()
    #expect(!exists("Archive.zip") && exists("a.txt.zip"))
  }

  @Test func copyUndoesToTheTrashAndRedoes() async throws {
    await operations.copy([folder.path + "/a.txt"], into: folder.path + "/dest")
    #expect(exists("dest/a.txt") && exists("a.txt"))
    #expect(changes.selected.last == [folder.path + "/dest/a.txt"])
    #expect(undo.undoActionName == "Copy")

    undo.undo()
    #expect(!exists("dest/a.txt"))
    #expect(try trashCount() == 1)

    undo.redo()
    #expect(exists("dest/a.txt"))
    #expect(try trashCount() == 0)
  }

  @Test func moveUndoesAndRedoes() async throws {
    await operations.move([folder.path + "/a.txt", folder.path + "/b.txt"], into: folder.path + "/dest")
    #expect(exists("dest/a.txt") && exists("dest/b.txt") && !exists("a.txt"))

    undo.undo()
    #expect(exists("a.txt") && exists("b.txt") && !exists("dest/a.txt"))

    undo.redo()
    #expect(exists("dest/a.txt") && !exists("b.txt"))
  }

  @Test func duplicateNamesTheCopy() async throws {
    await operations.duplicate([folder.path + "/a.txt"])
    #expect(exists("a copy.txt"))
    #expect(undo.undoActionName == "Duplicate")
  }

  @Test func renameUndoes() async throws {
    let renamed = await operations.rename(folder.path + "/a.txt", to: "c.txt")
    #expect(renamed == folder.path + "/c.txt")
    #expect(exists("c.txt") && !exists("a.txt"))

    undo.undo()
    #expect(exists("a.txt") && !exists("c.txt"))
    undo.redo()
    #expect(exists("c.txt"))
  }

  @Test func renamingSeveralItemsSwapsNamesAndUndoesInOneStep() async throws {
    let paths = [folder.path + "/a.txt", folder.path + "/b.txt"]
    let renamed = await operations.renameAll(paths, to: ["b.txt", "a.txt"])
    #expect(renamed == paths.reversed())
    #expect(try FileManager.default.attributesOfItem(atPath: folder.path + "/a.txt")[.size] as? Int == 1)

    undo.undo()
    #expect(try FileManager.default.attributesOfItem(atPath: folder.path + "/a.txt")[.size] as? Int == 3)
    undo.redo()
    #expect(try FileManager.default.attributesOfItem(atPath: folder.path + "/a.txt")[.size] as? Int == 1)
  }

  @Test func renameOntoATakenNameFails() async throws {
    let renamed = await operations.rename(folder.path + "/a.txt", to: "b.txt")
    #expect(renamed == nil)
    #expect(changes.failures.count == 1)
    #expect(!undo.canUndo)
  }

  @Test func newFolderUndoes() async throws {
    let created = try #require(await operations.newFolder(in: folder.path))
    #expect(created == folder.path + "/untitled folder")
    #expect(changes.selected.last == [created])

    undo.undo()
    #expect(!exists("untitled folder"))
  }

  @Test func trashPutsBackOnUndo() async throws {
    await operations.trash([folder.path + "/a.txt", folder.path + "/b.txt"])
    #expect(!exists("a.txt") && !exists("b.txt"))
    #expect(try trashCount() == 2)

    undo.undo()
    #expect(exists("a.txt") && exists("b.txt"))
    #expect(try trashCount() == 0)
  }

  private func size(_ name: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: folder.path + "/" + name)[.size] as? Int
  }

  /// Puts a 2-byte "a.txt" and "b.txt" in dest, and answers each clash with the next of `answers`.
  private func clashing(_ answers: [ClashAnswer?]) throws -> Asked {
    for name in ["a.txt", "b.txt"] {
      try Data(count: 2).write(to: URL(fileURLWithPath: folder.path + "/dest/" + name))
    }
    let asked = Asked()
    operations.resolve = { clash, remaining, _ in
      asked.names.append((clash.source as NSString).lastPathComponent)
      asked.remaining.append(remaining)
      return answers[asked.names.count - 1]
    }
    return asked
  }

  final class Asked {
    var names: [String] = []
    var remaining: [Int] = []
  }

  @Test func replacingTrashesTheItemThereAndUndoPutsItBack() async throws {
    let asked = try clashing([ClashAnswer(choice: .replace)])
    await operations.copy([folder.path + "/a.txt"], into: folder.path + "/dest")
    #expect(asked.names == ["a.txt"] && asked.remaining == [1])
    #expect(try size("dest/a.txt") == 3)
    #expect(try trashCount() == 1)
    #expect(changes.selected.last == [folder.path + "/dest/a.txt"])

    undo.undo()
    #expect(try size("dest/a.txt") == 2)
    #expect(try trashCount() == 1)

    undo.redo()
    #expect(try size("dest/a.txt") == 3)
    #expect(try trashCount() == 1)
  }

  @Test func applyToAllAnswersTheOtherClashes() async throws {
    let asked = try clashing([ClashAnswer(choice: .keepBoth, applyToAll: true)])
    await operations.move([folder.path + "/a.txt", folder.path + "/b.txt"], into: folder.path + "/dest")
    #expect(asked.remaining == [2])
    #expect(exists("dest/a 2.txt") && exists("dest/b 2.txt") && !exists("a.txt"))
    #expect(try trashCount() == 0)
  }

  @Test func eachClashIsAskedUntilApplyToAll() async throws {
    let asked = try clashing([ClashAnswer(choice: .keepBoth), ClashAnswer(choice: .replace)])
    await operations.move([folder.path + "/a.txt", folder.path + "/b.txt"], into: folder.path + "/dest")
    #expect(asked.names == ["a.txt", "b.txt"] && asked.remaining == [2, 1])
    #expect(try size("dest/b.txt") == 1 && exists("dest/a 2.txt"))

    undo.undo()
    #expect(try size("dest/b.txt") == 2 && exists("a.txt") && exists("b.txt") && !exists("dest/a 2.txt"))
  }

  @Test func stoppingChangesNothing() async throws {
    _ = try clashing([ClashAnswer(choice: .keepBoth), nil])
    await operations.copy([folder.path + "/a.txt", folder.path + "/b.txt"], into: folder.path + "/dest")
    #expect(try size("dest/a.txt") == 2 && !exists("dest/a 2.txt"))
    #expect(!undo.canUndo && changes.selected.isEmpty)
  }

  @Test func aCopyIsAJobUntilItEnds() async throws {
    let operations = operations
    var counts: [Int] = []
    operations.jobsDidChange = { counts.append(operations.jobs.count) }
    await operations.copy([folder.path + "/a.txt"], into: folder.path + "/dest")
    #expect(counts == [1, 0])
    #expect(exists("dest/a.txt"))
  }

  @Test func cancellingStopsWithoutAnErrorOrAnUndo() async throws {
    let operations = operations
    operations.jobsDidChange = { operations.cancelJobs() }
    await operations.move([folder.path + "/a.txt", folder.path + "/b.txt"], into: folder.path + "/dest")
    #expect(exists("a.txt") && exists("b.txt") && !exists("dest/a.txt"))
    #expect(changes.failures.isEmpty && !undo.canUndo)
  }

  @Test func tagsGoOnAndOffByColorAndUndoInOneStep() async throws {
    let (a, b) = (folder.path + "/a.txt", folder.path + "/b.txt")
    let colors = { (path: String) in itemTags(path: path).map(\.color) }
    await operations.setTag(6, on: true, for: [a, b])
    await operations.setTag(4, on: true, for: [a])
    #expect(colors(a) == [6, 4] && colors(b) == [6])
    #expect(itemTags(path: a).first?.name == Tags.name(6))

    await operations.setTag(6, on: false, for: [a, b])
    #expect(colors(a) == [4] && colors(b).isEmpty)
    #expect(undo.undoActionName == "Change Tags")
    #expect(changes.selected.last == [a, b])

    undo.undo()
    #expect(colors(a) == [6, 4] && colors(b) == [6])
    #expect(changes.selected.last == [a, b])
    undo.redo()
    #expect(colors(a) == [4] && colors(b).isEmpty)
  }

  @Test func operationsFinishingWithoutAnEventBetweenUndoOneByOne() async throws {
    #expect(undo.groupsByEvent)
    await operations.copy([folder.path + "/a.txt"], into: folder.path + "/dest")
    await operations.copy([folder.path + "/b.txt"], into: folder.path + "/dest")
    #expect(undo.groupingLevel == 0)
    undo.undo()
    #expect(exists("dest/a.txt") && !exists("dest/b.txt"))
  }

  @Test func partialFailureKeepsWhatWasDone() async throws {
    await operations.copy([folder.path + "/a.txt", folder.path + "/missing"], into: folder.path + "/dest")
    #expect(exists("dest/a.txt"))
    #expect(changes.failures.count == 1)

    undo.undo()
    #expect(!exists("dest/a.txt"))
  }
}

struct HistoryTests {
  @Test func backAndForward() {
    var history = History()
    history.visit("/a")
    history.visit("/b")
    history.visit("/c")
    #expect(history.canGoBack && !history.canGoForward)

    history.goBack()
    history.goBack()
    #expect(history.current == "/a")
    #expect(history.forward == ["/c", "/b"])

    history.goForward()
    #expect(history.current == "/b")
  }

  @Test func visitingDropsForwardAndIgnoresTheSameFolder() {
    var history = History()
    history.visit("/a")
    history.visit("/b")
    history.goBack()
    history.visit("/a")
    #expect(history.canGoForward)

    history.visit("/c")
    #expect(!history.canGoForward)
    #expect(history.back == ["/a"])
  }
}

struct FolderWatcherTests {
  /// Waits for the watcher's first callback after `change` runs.
  private func firstChange(
    in path: String,
    waiting timeout: Duration = .seconds(5),
    after change: () throws -> Void
  ) async throws -> FolderWatcher.Change? {
    let (changes, continuation) = AsyncStream.makeStream(of: FolderWatcher.Change?.self)
    var armed = false
    let watcher = FolderWatcher(path: path, latency: 0.05) { if armed { continuation.yield($0) } }
    // Lets the events of the folder's own setup go by.
    try await Task.sleep(for: .milliseconds(300))
    armed = true
    try change()
    let timer = Task {
      try await Task.sleep(for: timeout)
      continuation.yield(nil)
    }
    defer { timer.cancel() }
    var iterator = changes.makeAsyncIterator()
    let first = await iterator.next()
    withExtendedLifetime(watcher) {}
    return first ?? nil
  }

  @Test func reportsAFileCreated() async throws {
    let folder = try TempFolder(files: [:])
    let change = try await firstChange(in: folder.path) {
      try Data().write(to: URL(fileURLWithPath: folder.path + "/new.txt"))
    }
    #expect(change == .content)
  }

  @Test func ignoresChangesInSubfolders() async throws {
    let folder = try TempFolder(files: [:], folders: ["sub"])
    let change = try await firstChange(in: folder.path, waiting: .seconds(1)) {
      try Data().write(to: URL(fileURLWithPath: folder.path + "/sub/deep.txt"))
    }
    #expect(change == nil)
  }

  @Test func reportsTheFolderMoved() async throws {
    let folder = try TempFolder(files: [:], folders: ["watched"])
    let change = try await firstChange(in: folder.path + "/watched") {
      try FileManager.default.moveItem(atPath: folder.path + "/watched", toPath: folder.path + "/moved")
    }
    #expect(change == .folder)
  }
}
