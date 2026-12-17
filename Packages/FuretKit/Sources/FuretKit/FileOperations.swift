import AppKit
import FuretCore

struct OperationError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// One reversible file-system step. Applying a step yields the step that undoes it.
enum FileStep: Equatable {
  case move(from: String, to: String)
  case rename(path: String, to: String)
  case renameAll(paths: [String], to: [String])
  case trash(path: String)
}

/// Runs file operations through furet-core off the main thread and records each one on the
/// undo stack, Finder-style: undoing a copy trashes the copies, undoing a trash puts items back.
final class FileOperations {
  let undoManager: UndoManager
  /// Moves an item to the Trash and returns where it landed. Tests swap it to spare the real Trash.
  var trashItem: @Sendable (URL) throws -> URL = { url in
    var landed: NSURL?
    try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
    return (landed as URL?) ?? url
  }
  /// After any change on disk: the paths to select once the folder is read again.
  var didChange: (_ select: [String]) -> Void = { _ in }
  var didFail: (_ message: String) -> Void = { _ in }

  init(undoManager: UndoManager) {
    self.undoManager = undoManager
  }

  func copy(_ paths: [String], into dir: String) async {
    let outcome = await Task.detached { copyItems(sources: paths, into: dir) }.value
    finish(outcome, action: String(localized: "Copy", bundle: .module)) { .trash(path: $0.destination) }
  }

  func move(_ paths: [String], into dir: String) async {
    let outcome = await Task.detached { moveItems(sources: paths, into: dir) }.value
    finish(outcome, action: String(localized: "Move", bundle: .module)) {
      .move(from: $0.destination, to: $0.source)
    }
  }

  /// Copies each item next to itself as "name copy".
  func duplicate(_ paths: [String]) async {
    guard let dir = paths.first.map({ ($0 as NSString).deletingLastPathComponent }) else { return }
    let outcome = await Task.detached { copyItems(sources: paths, into: dir) }.value
    finish(outcome, action: String(localized: "Duplicate", bundle: .module)) { .trash(path: $0.destination) }
  }

  func trash(_ paths: [String]) async {
    let trashItem = trashItem
    let result = await Task.detached { () -> (undo: [FileStep], error: String?) in
      var undo: [FileStep] = []
      for path in paths {
        do {
          let landed = try trashItem(URL(fileURLWithPath: path))
          undo.insert(.move(from: landed.path, to: path), at: 0)
        } catch {
          return (undo, error.localizedDescription)
        }
      }
      return (undo, nil)
    }.value
    register(result.undo, action: String(localized: "Move to Trash", bundle: .module))
    if let error = result.error { didFail(error) }
    didChange([])
  }

  @discardableResult
  func rename(_ path: String, to name: String) async -> String? {
    let result = await Task.detached { Result { try renameItem(path: path, newName: name) } }.value
    switch result {
    case .success(let renamed):
      register(
        [.rename(path: renamed, to: (path as NSString).lastPathComponent)],
        action: String(localized: "Rename", bundle: .module)
      )
      didChange([renamed])
      return renamed
    case .failure(let error):
      didFail(Self.message(error))
      return nil
    }
  }

  /// Renames all the items or none, undone in one step.
  @discardableResult
  func renameAll(_ paths: [String], to names: [String]) async -> [String]? {
    let result = await Task.detached { Result { try renameItems(paths: paths, names: names) } }.value
    switch result {
    case .success(let renamed):
      register(
        [.renameAll(paths: renamed, to: paths.map { ($0 as NSString).lastPathComponent })],
        action: String(localized: "Rename", bundle: .module)
      )
      didChange(renamed)
      return renamed
    case .failure(let error):
      didFail(Self.message(error))
      return nil
    }
  }

  func newFolder(in dir: String) async -> String? {
    let result = await Task.detached { Result { try createFolder(dir: dir) } }.value
    switch result {
    case .success(let folder):
      register([.trash(path: folder)], action: String(localized: "New Folder", bundle: .module))
      didChange([folder])
      return folder
    case .failure(let error):
      didFail(Self.message(error))
      return nil
    }
  }

  /// Finder aliases ("name alias"), which follow the original when it moves.
  func makeAliases(_ paths: [String], into dir: String) {
    var undo: [FileStep] = []
    var created: [String] = []
    for path in paths {
      let original = URL(fileURLWithPath: path)
      let name = original.deletingPathExtension().lastPathComponent
      let alias = (1...).lazy
        .map { n in URL(fileURLWithPath: dir).appendingPathComponent(n == 1 ? "\(name) alias" : "\(name) alias \(n)") }
        .first { !FileManager.default.fileExists(atPath: $0.path) }!
      do {
        let bookmark = try original.bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(bookmark, to: alias)
        undo.insert(.trash(path: alias.path), at: 0)
        created.append(alias.path)
      } catch {
        didFail(error.localizedDescription)
        break
      }
    }
    register(undo, action: String(localized: "Make Alias", bundle: .module))
    didChange(created)
  }

  /// Finder's Compress: "name.zip" for one item, "Archive.zip" for several, in their folder.
  /// Undo trashes the archive.
  @discardableResult
  func compress(_ paths: [String]) async -> String? {
    guard let first = paths.first else { return nil }
    let dir = (first as NSString).deletingLastPathComponent
    let name = paths.count == 1 ? (first as NSString).lastPathComponent + ".zip" : "Archive.zip"
    let archive = availablePath(dir: dir, name: name)
    let result = await Task.detached { Result { try Self.zip(paths, into: archive) } }.value
    switch result {
    case .success:
      register([.trash(path: archive)], action: String(localized: "Compress", bundle: .module))
      didChange([archive])
      return archive
    case .failure(let error):
      try? FileManager.default.removeItem(atPath: archive)
      didFail(Self.message(error))
      return nil
    }
  }

  /// ditto writes the zip Finder would, resource forks and extended attributes included. It takes
  /// one source: several items are cloned into a folder first, which costs nothing on APFS.
  nonisolated private static func zip(_ paths: [String], into archive: String) throws {
    let manager = FileManager.default
    var arguments = ["-c", "-k", "--sequesterRsrc"]
    var staging: URL?
    defer { if let staging { try? manager.removeItem(at: staging) } }
    var isFolder: ObjCBool = false
    if paths.count == 1 {
      // --keepParent keeps a folder's name; on a file it would put the file in its own folder's.
      manager.fileExists(atPath: paths[0], isDirectory: &isFolder)
      arguments += (isFolder.boolValue ? ["--keepParent"] : []) + [paths[0]]
    } else {
      let folder = try manager.url(
        for: .itemReplacementDirectory,
        in: .userDomainMask,
        appropriateFor: URL(fileURLWithPath: archive),
        create: true
      )
      staging = folder
      for path in paths {
        try manager.copyItem(atPath: path, toPath: folder.appending(path: (path as NSString).lastPathComponent).path)
      }
      arguments.append(folder.path)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = arguments + [archive]
    let errors = Pipe()
    process.standardError = errors
    try process.run()
    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw OperationError(message: message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
  }

  // MARK: Undo

  private func finish(_ outcome: Outcome, action: String, undo: (Transfer) -> FileStep) {
    register(outcome.done.reversed().map(undo), action: action)
    if let error = outcome.error { didFail(error) }
    didChange(outcome.done.map(\.destination))
  }

  /// Registers `steps` as the undo of what just happened; while undoing, that is the redo.
  private func register(_ steps: [FileStep], action: String) {
    guard !steps.isEmpty else { return }
    // An explicit group outside undo and redo, so the action is complete whatever the run loop does.
    let grouped = undoManager.groupingLevel == 0
    if grouped { undoManager.beginUndoGrouping() }
    undoManager.registerUndo(withTarget: self) { operations in operations.replay(steps, action: action) }
    undoManager.setActionName(action)
    if grouped { undoManager.endUndoGrouping() }
  }

  /// Undo and redo run synchronously: AppKit expects the inverse registered before they return.
  private func replay(_ steps: [FileStep], action: String) {
    var inverse: [FileStep] = []
    var touched: [String] = []
    for step in steps {
      do {
        let (undo, path) = try apply(step)
        inverse.insert(undo, at: 0)
        if let path { touched.append(path) }
      } catch {
        didFail(Self.message(error))
        break
      }
    }
    register(inverse, action: action)
    didChange(touched)
  }

  private func apply(_ step: FileStep) throws -> (undo: FileStep, result: String?) {
    switch step {
    case .move(let from, let to):
      try moveItemTo(source: from, destination: to)
      return (.move(from: to, to: from), to)
    case .rename(let path, let name):
      let renamed = try renameItem(path: path, newName: name)
      return (.rename(path: renamed, to: (path as NSString).lastPathComponent), renamed)
    case .renameAll(let paths, let names):
      let renamed = try renameItems(paths: paths, names: names)
      return (.renameAll(paths: renamed, to: paths.map { ($0 as NSString).lastPathComponent }), renamed.first)
    case .trash(let path):
      let landed = try trashItem(URL(fileURLWithPath: path))
      return (.move(from: landed.path, to: path), nil)
    }
  }

  static func message(_ error: any Error) -> String {
    if case FuretError.Io(let message) = error { return message }
    return error.localizedDescription
  }
}
