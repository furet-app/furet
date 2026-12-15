import FuretCore
import Testing

@testable import FuretKit

struct FormatTests {
  @Test(arguments: [
    ("Calculator.app", true),
    ("Notes.rtfd", true),
    ("Plugin.bundle", true),
    ("src", false),
    ("archive.zip", false),
    ("release-1.2", false),
  ])
  func packagesAreKnownByTheirType(name: String, isPackage: Bool) {
    #expect(Format.isPackage(name) == isPackage)
  }

  @Test func foldersOpenInFuretButPackagesDoNot() {
    let folder = Row(name: "src", path: "/tmp/src", kind: .dir, size: 0, modified: nil)
    let app = Row(name: "Calculator.app", path: "/Applications/Calculator.app", kind: .dir, size: 0, modified: nil)
    #expect(Format.isFolder(folder))
    #expect(!Format.isFolder(app))
    #expect(Format.kind(app) != Format.kind(folder))
  }
}
