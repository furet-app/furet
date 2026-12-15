// swift-tools-version: 6.2
import PackageDescription

let concurrency: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
]

// UI-facing targets run on the main actor by default, like the app target.
let mainActorByDefault: [SwiftSetting] = concurrency + [.defaultIsolation(MainActor.self)]

let package = Package(
  name: "FuretKit",
  defaultLocalization: "en",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "FuretKit", targets: ["FuretKit"])
  ],
  targets: [
    // furet-core's static library and C header, built by scripts/build-core.sh.
    .binaryTarget(name: "FuretFFI", path: "FuretFFI.xcframework"),
    // UniFFI's generated Swift bindings over FuretFFI, also written by scripts/build-core.sh.
    .target(
      name: "FuretCore",
      dependencies: ["FuretFFI"],
      swiftSettings: concurrency,
      // furet-core's store uses the system SQLite.
      linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    .target(
      name: "FuretKit",
      dependencies: ["FuretCore"],
      resources: [.process("Localizable.xcstrings")],
      swiftSettings: mainActorByDefault
    ),
    .testTarget(
      name: "FuretKitTests",
      dependencies: ["FuretKit", "FuretCore"],
      swiftSettings: mainActorByDefault
    ),
  ]
)
