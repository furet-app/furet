import AppKit
import FuretCore
import UniformTypeIdentifiers

enum Format {
  private static let dates: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = true
    return formatter
  }()

  private static var kinds: [String: String] = [:]
  private static var packageExtensions: [String: Bool] = [:]

  static func size(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
  }

  static func date(_ secondsSince1970: Double) -> String {
    dates.string(from: Date(timeIntervalSince1970: secondsSince1970))
  }

  static func kind(_ row: Row) -> String {
    if isFolder(row) { return String(localized: "Folder", bundle: .module) }
    let ext = (row.name as NSString).pathExtension.lowercased()
    if let kind = kinds[ext] { return kind }
    let kind = UTType(filenameExtension: ext)?.localizedDescription ?? String(localized: "Document", bundle: .module)
    kinds[ext] = kind
    return kind
  }

  /// A folder to open in Furet, as opposed to a package (.app, .rtfd...) that opens like a file.
  static func isFolder(_ row: Row) -> Bool {
    row.kind == .dir && !isPackage(row.name)
  }

  /// By type, without touching the disk: NSWorkspace.isFilePackage stats the folder, on every row shown.
  static func isPackage(_ name: String) -> Bool {
    let ext = (name as NSString).pathExtension.lowercased()
    guard !ext.isEmpty else { return false }
    if let known = packageExtensions[ext] { return known }
    let package = UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) ?? false
    packageExtensions[ext] = package
    return package
  }

  /// Where a search result is: its folder under the searched one, or the searched one's name.
  static func folder(of path: String, under scope: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    // The whole Mac: where it is, from the home folder when inside it.
    if scope == "/" { return (parent as NSString).abbreviatingWithTildeInPath }
    let prefix = scope.hasSuffix("/") ? scope : scope + "/"
    guard parent.hasPrefix(prefix) else { return FileManager.default.displayName(atPath: parent) }
    return String(parent.dropFirst(prefix.count))
  }

  static func ms(_ duration: Duration) -> String {
    let (seconds, attoseconds) = duration.components
    return String(format: "%.1f ms", Double(seconds) * 1000 + Double(attoseconds) / 1e15)
  }
}
