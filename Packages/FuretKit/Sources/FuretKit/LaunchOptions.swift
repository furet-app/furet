import Foundation
import FuretCore

/// What the app was launched with: environment variables for development and benchmarks.
public struct LaunchOptions: Sendable {
  /// `FURET_DIR`: the only folder to open. Without it, the windows of last time open again, or home.
  public var directory: String?
  /// `FURET_BENCH=1` scrolls and sorts by itself, prints timings and quits; `FURET_BENCH=sort` only sorts.
  public var bench: Bench.Mode?
  /// `FURET_SNAPSHOT=<png>` captures the window once it settled, then quits.
  public var snapshot: String?
  /// `FURET_SEARCH=<query>` types a search once the folder is open: with `FURET_BENCH`, times
  /// the walk and each keystroke; with `FURET_SNAPSHOT`, captures the results.
  public var search: String?
  /// Where folder sorts, visits and windows are remembered; nil remembers nothing past this run.
  /// `FURET_STATE=<file>` puts it elsewhere, `FURET_STATE=memory` keeps nothing.
  public var stateFile: String?
  /// `FURET_CONTROL=<socket>`, Debug builds only: `scripts/furet` drives the app through it.
  public var control: String?

  public init(
    directory: String? = nil,
    bench: Bench.Mode? = nil,
    snapshot: String? = nil,
    search: String? = nil,
    stateFile: String? = nil,
    control: String? = nil
  ) {
    self.directory = directory
    self.bench = bench
    self.snapshot = snapshot
    self.search = search
    self.stateFile = stateFile
    self.control = control
  }

  public static func fromEnvironment() -> LaunchOptions {
    let env = ProcessInfo.processInfo.environment
    let bench = env["FURET_BENCH"].map { $0 == "sort" ? Bench.Mode.sortsOnly : .scrollAndSort }
    let snapshot = env["FURET_SNAPSHOT"]
    // Benchmarks and snapshots sort on their own: they must not change what the user's folders remember.
    let stateFile: String? =
      switch env["FURET_STATE"] {
      case "memory": nil
      case let file?: file
      case nil where bench != nil || snapshot != nil: nil
      case nil:
        URL.applicationSupportDirectory.appending(
          components: Bundle.main.bundleIdentifier ?? "app.furet", "state.sqlite"
        )
        .path
      }
    return LaunchOptions(
      directory: env["FURET_DIR"],
      bench: bench,
      snapshot: snapshot,
      search: env["FURET_SEARCH"],
      stateFile: stateFile,
      control: env["FURET_CONTROL"]
    )
  }
}

extension LaunchOptions {
  /// The state file, or a store that forgets on quit when there is none or it can't be opened.
  func openStore() -> Store {
    if let stateFile {
      do {
        try FileManager.default.createDirectory(
          atPath: (stateFile as NSString).deletingLastPathComponent,
          withIntermediateDirectories: true
        )
        return try Store.open(path: stateFile)
      } catch {
        log.error("cannot open \(stateFile, privacy: .public): \(FileOperations.message(error), privacy: .public)")
      }
    }
    do {
      return try Store.inMemory()
    } catch {
      fatalError("cannot create an in-memory store: \(error)")
    }
  }
}
