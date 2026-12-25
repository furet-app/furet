import Foundation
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
    let folder = Row(
      name: "src", path: "/tmp/src", kind: .dir, size: 0, modified: nil, added: nil, depth: 0, expanded: false,
      folderSize: nil, tagColors: Data())
    let app = Row(
      name: "Calculator.app", path: "/Applications/Calculator.app", kind: .dir, size: 0, modified: nil, added: nil,
      depth: 0, expanded: false, folderSize: nil, tagColors: Data())
    #expect(Format.isFolder(folder))
    #expect(!Format.isFolder(app))
    #expect(Format.kind(app) != Format.kind(folder))
  }

  @Test func infoSizeReadsLikeFinder() {
    let file = SizeProgress(bytes: 12, onDisk: 4096, items: 0, done: true)
    #expect(InfoWindowController.sizeText(file, isFolder: false) == "12 bytes (4 KB on disk)")
    let folder = SizeProgress(bytes: 12, onDisk: 4096, items: 1, done: true)
    #expect(InfoWindowController.sizeText(folder, isFolder: true) == "12 bytes (4 KB on disk) for 1 item")
  }

  @Test func onlyRemovableOrExternalVolumesEject() {
    #expect(!Volumes.isEjectable("/"))
    #expect(!Volumes.isEjectable(NSHomeDirectory()))
  }
}
