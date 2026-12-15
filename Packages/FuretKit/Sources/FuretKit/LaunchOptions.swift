import Foundation

/// What the app was launched with: environment variables for development and benchmarks.
public struct LaunchOptions: Sendable {
  /// `FURET_DIR`: the folder to open, home by default.
  public var directory: String
  /// `FURET_BENCH=1` scrolls and sorts by itself, prints timings and quits; `FURET_BENCH=sort` only sorts.
  public var bench: Bench.Mode?
  /// `FURET_SNAPSHOT=<png>` captures the window once it settled, then quits.
  public var snapshot: String?

  public init(directory: String, bench: Bench.Mode? = nil, snapshot: String? = nil) {
    self.directory = directory
    self.bench = bench
    self.snapshot = snapshot
  }

  public static func fromEnvironment() -> LaunchOptions {
    let env = ProcessInfo.processInfo.environment
    return LaunchOptions(
      directory: env["FURET_DIR"] ?? FileManager.default.homeDirectoryForCurrentUser.path,
      bench: env["FURET_BENCH"].map { $0 == "sort" ? .sortsOnly : .scrollAndSort },
      snapshot: env["FURET_SNAPSHOT"]
    )
  }
}
