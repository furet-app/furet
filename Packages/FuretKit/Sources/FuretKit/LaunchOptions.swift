import Foundation
import FuretCore

/// What the app was launched with: environment variables for development and benchmarks.
public struct LaunchOptions: Sendable {
  /// `FURET_DIR`: the folder to open, home by default.
  public var directory: String
  /// `FURET_BENCH=1` scrolls and sorts by itself, prints timings and quits; `FURET_BENCH=sort` only sorts.
  public var bench: Bench.Mode?
  /// `FURET_SNAPSHOT=<png>` captures the window once it settled, then quits.
  public var snapshot: String?
  /// Where folder sorts are remembered; nil remembers nothing past this run.
  public var stateFile: String?

  public init(directory: String, bench: Bench.Mode? = nil, snapshot: String? = nil, stateFile: String? = nil) {
    self.directory = directory
    self.bench = bench
    self.snapshot = snapshot
    self.stateFile = stateFile
  }

  public static func fromEnvironment() -> LaunchOptions {
    let env = ProcessInfo.processInfo.environment
    let bench = env["FURET_BENCH"].map { $0 == "sort" ? Bench.Mode.sortsOnly : .scrollAndSort }
    let snapshot = env["FURET_SNAPSHOT"]
    // Benchmarks and snapshots sort on their own: they must not change what the user's folders remember.
    let stateFile =
      bench == nil && snapshot == nil
      ? URL.applicationSupportDirectory.appending(
        components: Bundle.main.bundleIdentifier ?? "app.furet", "state.sqlite"
      )
      .path : nil
    return LaunchOptions(
      directory: env["FURET_DIR"] ?? FileManager.default.homeDirectoryForCurrentUser.path,
      bench: bench,
      snapshot: snapshot,
      stateFile: stateFile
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
