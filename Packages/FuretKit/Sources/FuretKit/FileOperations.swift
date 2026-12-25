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
  /// Gives each item the Finder tags of the same index.
  case tags(paths: [String], names: [[String]])
}

/// What to do with an item whose name is taken where it goes, and whether for every such item.
struct ClashAnswer: Equatable {
  enum Choice { case replace, keepBoth }
  var choice: Choice
  var applyToAll = false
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
  /// Asks what to do when a copy or move lands on a taken name; nil stops before anything happens.
  /// `remaining` counts this clash and the ones after it.
  var resolve: (_ clash: Clash, _ remaining: Int, _ moving: Bool) async -> ClashAnswer? = { _, _, _ in
    ClashAnswer(choice: .keepBoth, applyToAll: true)
  }

  /// The copies and moves under way, for their progress.
  private(set) var jobs: [Job] = []
  var jobsDidChange: () -> Void = {}

  struct Job {
    let job: FileJob
    let moving: Bool
  }

  init(undoManager: UndoManager) {
    self.undoManager = undoManager
  }

  func copy(_ paths: [String], into dir: String) async {
    await transfer(paths, into: dir, moving: false, action: String(localized: "Copy", bundle: .module))
  }

  func move(_ paths: [String], into dir: String) async {
    await transfer(paths, into: dir, moving: true, action: String(localized: "Move", bundle: .module))
  }

  /// Copies each item next to itself as "name copy".
  func duplicate(_ paths: [String]) async {
    guard let dir = paths.first.map({ ($0 as NSString).deletingLastPathComponent }) else { return }
    await transfer(paths, into: dir, moving: false, action: String(localized: "Duplicate", bundle: .module))
  }

  /// Cancels every copy and move under way: what they already did stays, and can be undone.
  func cancelJobs() {
    for job in jobs { job.job.cancel() }
  }

  /// A replaced item goes to the Trash just before the one replacing it lands, so a failure
  /// midway leaves the others in place, and undo puts it back.
  private func transfer(_ paths: [String], into dir: String, moving: Bool, action: String) async {
    let found = await Task.detached { clashes(sources: paths, into: dir) }.value
    var replacing: [String: String] = [:]
    var answer: ClashAnswer?
    for (index, clash) in found.enumerated() {
      if answer?.applyToAll != true {
        guard let asked = await resolve(clash, found.count - index, moving) else { return }
        answer = asked
      }
      if answer?.choice == .replace { replacing[clash.source] = clash.existing }
    }
    let trashItem = trashItem
    let replacements = replacing
    let job = FileJob()
    jobs.append(Job(job: job, moving: moving))
    jobsDidChange()
    let result = await Task.detached { () -> (undo: [FileStep], done: [String], error: String?) in
      var undo: [FileStep] = []
      var done: [String] = []
      job.count(sources: paths, into: dir, moving: moving)
      for path in paths {
        if job.progress().cancelled { break }
        if let existing = replacements[path] {
          do {
            let landed = try trashItem(URL(fileURLWithPath: existing))
            undo.insert(.move(from: landed.path, to: existing), at: 0)
          } catch {
            return (undo, done, error.localizedDescription)
          }
        }
        let outcome = moving ? job.moveItems(sources: [path], into: dir) : job.copyItems(sources: [path], into: dir)
        for transfer in outcome.done {
          undo.insert(
            moving ? .move(from: transfer.destination, to: transfer.source) : .trash(path: transfer.destination),
            at: 0
          )
          done.append(transfer.destination)
        }
        if let error = outcome.error { return (undo, done, error) }
      }
      return (undo, done, nil)
    }.value
    jobs.removeAll { $0.job === job }
    jobsDidChange()
    register(result.undo, action: action)
    if let error = result.error { didFail(error) }
    didChange(result.done)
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

  /// Puts the Finder tag of `color` on the items, or takes their tags of that color off them, in one
  /// undo step. A tag goes on under the name the user gives that color.
  func setTag(_ color: UInt8, on: Bool, for paths: [String]) async {
    let (name, originals) = (Tags.name(color), paths)
    let result = await Task.detached { () -> (undo: [FileStep], changed: [String], error: String?) in
      var (paths, names) = ([String](), [[String]]())
      for path in originals {
        let tags = itemTags(path: path)
        guard tags.contains(where: { $0.color == color }) != on else { continue }
        paths.append(path)
        names.append(on ? tags.map(\.name) + [name] : tags.filter { $0.color != color }.map(\.name))
      }
      do {
        let before = try Self.setTags(names, of: paths)
        return ([.tags(paths: paths, names: before)], paths, nil)
      } catch let error as TagError {
        let done = Array(paths.prefix(error.done.count))
        return (done.isEmpty ? [] : [.tags(paths: done, names: error.done)], done, error.message)
      } catch {
        return ([], [], error.localizedDescription)
      }
    }.value
    register(result.undo, action: String(localized: "Change Tags", bundle: .module))
    if let error = result.error { didFail(error) }
    // The selection stays as it was, items left unchanged included.
    if !result.changed.isEmpty { didChange(paths) }
  }

  private struct TagError: LocalizedError {
    /// The tags of the items changed before the failure, as they were.
    let done: [[String]]
    let message: String
    var errorDescription: String? { message }
  }

  /// Sets each item's tags and returns those it had. Stops at the first failure, with a `TagError`.
  nonisolated private static func setTags(_ names: [[String]], of paths: [String]) throws -> [[String]] {
    var before: [[String]] = []
    for (path, names) in Swift.zip(paths, names) {
      let url = URL(fileURLWithPath: path)
      let old = (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
      do {
        // URLResourceValues sets tags from macOS 26 only.
        try (url as NSURL).setResourceValue(names, forKey: .tagNamesKey)
      } catch {
        throw TagError(done: before, message: error.localizedDescription)
      }
      before.append(old)
    }
    return before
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

  /// Registers `steps` as the undo of what just happened; while undoing, that is the redo.
  private func register(_ steps: [FileStep], action: String) {
    guard !steps.isEmpty else { return }
    guard undoManager.groupingLevel == 0 else {
      // Inside undo, redo or the group of the event that did the work: it belongs there.
      undoManager.registerUndo(withTarget: self) { operations in operations.replay(steps, action: action) }
      undoManager.setActionName(action)
      return
    }
    // An explicit group, as the work finished after the event that started it. Grouping by event
    // would open one more around it, which stays open until the next event and takes in the next
    // operations to finish.
    let byEvent = undoManager.groupsByEvent
    undoManager.groupsByEvent = false
    undoManager.beginUndoGrouping()
    undoManager.registerUndo(withTarget: self) { operations in operations.replay(steps, action: action) }
    undoManager.setActionName(action)
    undoManager.endUndoGrouping()
    undoManager.groupsByEvent = byEvent
  }

  /// Undo and redo run synchronously: AppKit expects the inverse registered before they return.
  private func replay(_ steps: [FileStep], action: String) {
    var inverse: [FileStep] = []
    var touched: [String] = []
    for step in steps {
      do {
        let (undo, paths) = try apply(step)
        inverse.insert(undo, at: 0)
        touched += paths
      } catch {
        didFail(Self.message(error))
        break
      }
    }
    register(inverse, action: action)
    didChange(touched)
  }

  private func apply(_ step: FileStep) throws -> (undo: FileStep, result: [String]) {
    switch step {
    case .move(let from, let to):
      try moveItemTo(source: from, destination: to)
      return (.move(from: to, to: from), [to])
    case .rename(let path, let name):
      let renamed = try renameItem(path: path, newName: name)
      return (.rename(path: renamed, to: (path as NSString).lastPathComponent), [renamed])
    case .renameAll(let paths, let names):
      let renamed = try renameItems(paths: paths, names: names)
      return (.renameAll(paths: renamed, to: paths.map { ($0 as NSString).lastPathComponent }), renamed)
    case .tags(let paths, let names):
      let before = try Self.setTags(names, of: paths)
      return (.tags(paths: paths, names: before), paths)
    case .trash(let path):
      let landed = try trashItem(URL(fileURLWithPath: path))
      return (.move(from: landed.path, to: path), [])
    }
  }

  static func message(_ error: any Error) -> String {
    if case FuretError.Io(let message) = error { return message }
    return error.localizedDescription
  }
}
