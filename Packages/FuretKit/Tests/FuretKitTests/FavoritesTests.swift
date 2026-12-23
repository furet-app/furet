import AppKit
import FuretCore
import Testing

@testable import FuretKit

struct FavoritesTests {
  @Test func addingMovingAndRemovingFavoritesShowsInTheSidebar() throws {
    let folder = try TempFolder(files: ["note.txt": 1], folders: ["a", "b", "c"])
    let (a, b, c) = (folder.path + "/a", folder.path + "/b", folder.path + "/c")
    let store = try Store.inMemory()
    let sidebar = SidebarController(store: store)
    _ = sidebar.view
    let defaults = Place.allCases.map(\.path)
    #expect(Favorites.paths(store) == defaults)

    Favorites.add([a, b], store)
    #expect(Favorites.paths(store) == defaults + [a, b])
    Favorites.add([c], at: 0, store)
    Favorites.add([b], at: 0, store)
    #expect(Favorites.paths(store) == [b, c] + defaults + [a])
    #expect(sidebar.sections[0].children.map(\.path) == [b, c] + defaults + [a])

    Favorites.remove(c, store)
    try FileManager.default.removeItem(atPath: a)
    Favorites.add([], store)
    #expect(sidebar.sections[0].children.map(\.path) == [b] + defaults)
    #expect(Favorites.paths(store).last == a)

    #expect(!Favorites.canAdd(folder.path + "/note.txt"))
    #expect(!Favorites.canAdd("/System/Applications/Calculator.app"))
  }
}

/// A drag over the sidebar, without a mouse: synthetic XCTest drags never start one from the list.
private final class FakeDrag: NSObject, NSDraggingInfo {
  let draggingPasteboard = NSPasteboard(name: .init("furet-test-\(UUID().uuidString)"))
  var draggingSourceOperationMask: NSDragOperation = [.copy, .move, .link, .generic]
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  var draggedImage: NSImage? { nil }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation: NSDraggingFormation = .default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  init(files: [String] = [], favorite: String? = nil) {
    super.init()
    draggingPasteboard.clearContents()
    if let favorite {
      draggingPasteboard.setString(favorite, forType: .favorite)
    } else {
      draggingPasteboard.writeObjects(files.map { URL(fileURLWithPath: $0) as NSURL })
    }
  }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
  func resetSpringLoading() {}
}

struct SidebarDropTests {
  @Test func foldersDropBetweenFavoritesAndItemsDropIntoThem() throws {
    let folder = try TempFolder(files: ["note.txt": 1], folders: ["a", "b"])
    let (a, b, note) = (folder.path + "/a", folder.path + "/b", folder.path + "/note.txt")
    let store = try Store.inMemory()
    let sidebar = SidebarController(store: store)
    _ = sidebar.view
    var dropped: ([String], String, NSDragOperation)?
    sidebar.drop = { dropped = ($0, $1, $2) }
    let outline = sidebar.outline
    let favorites = { sidebar.sections[0] }
    let home = Place.home.path

    let folderDrag = FakeDrag(files: [b])
    #expect(
      sidebar.outlineView(outline, validateDrop: folderDrag, proposedItem: favorites(), proposedChildIndex: 1) == .link)
    #expect(sidebar.outlineView(outline, acceptDrop: folderDrag, item: favorites(), childIndex: 1))
    #expect(Favorites.paths(store).prefix(2) == [home, b])

    let fileDrag = FakeDrag(files: [note])
    #expect(
      sidebar.outlineView(outline, validateDrop: fileDrag, proposedItem: favorites(), proposedChildIndex: 1) == [])
    let bRow = try #require(favorites().children.first { $0.path == b })
    #expect(
      sidebar.outlineView(outline, validateDrop: fileDrag, proposedItem: bRow, proposedChildIndex: -1) == .move)
    #expect(sidebar.outlineView(outline, acceptDrop: fileDrag, item: bRow, childIndex: -1))
    #expect(dropped?.0 == [note] && dropped?.1 == b && dropped?.2 == .move)

    Favorites.add([a], store)
    let move = FakeDrag(favorite: a)
    let homeRow = try #require(favorites().children.first)
    #expect(sidebar.outlineView(outline, validateDrop: move, proposedItem: homeRow, proposedChildIndex: -1) == .move)
    #expect(sidebar.outlineView(outline, acceptDrop: move, item: favorites(), childIndex: 0))
    #expect(Favorites.paths(store).prefix(3) == [a, home, b])
  }
}
