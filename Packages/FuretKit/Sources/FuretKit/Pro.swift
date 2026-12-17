import AppKit
import FuretCore

/// What Furet Pro adds, as the Furet Pro window lists it.
enum ProFeature: CaseIterable {
  case folderSizes, twoPanes, batchRename, contentSearch

  var title: String {
    switch self {
    case .folderSizes: String(localized: "Folder sizes", bundle: .module)
    case .twoPanes: String(localized: "Two panes", bundle: .module)
    case .batchRename: String(localized: "Batch rename", bundle: .module)
    case .contentSearch: String(localized: "Search in contents", bundle: .module)
    }
  }

  var detail: String {
    switch self {
    case .folderSizes:
      String(localized: "See how much each folder holds right in the list, and sort by it.", bundle: .module)
    case .twoPanes:
      String(
        localized:
          "Two folders side by side in one window. Tab goes from one to the other, F5 and F6 copy or move across.",
        bundle: .module)
    case .batchRename:
      String(
        localized:
          "Rename many items at once: replace text, add some, or number them, with every new name shown first.",
        bundle: .module)
    case .contentSearch:
      String(
        localized: "Find files by the text inside them, in a folder and everything under it, as you type.",
        bundle: .module)
    }
  }

  var symbol: String {
    switch self {
    case .folderSizes: "chart.bar.doc.horizontal"
    case .twoPanes: "rectangle.split.2x1"
    case .batchRename: "character.cursor.ibeam"
    case .contentSearch: "doc.text.magnifyingglass"
    }
  }
}

/// Furet Pro on this Mac: the trial, counted in days of use, and the license Polar issued.
final class ProController {
  static let didChange = Notification.Name("FuretProDidChange")
  static let price = "$29"

  let store: Store
  let polar: Polar
  /// This version's release date, which the license's year of updates must cover. Unknown in
  /// development builds.
  let released: Date?
  /// Tests answer for Polar.
  var send: Polar.Send = { try await URLSession.shared.data(for: $0) }
  private(set) var status: ProStatus = .free

  var unlocked: Bool {
    switch status {
    case .trial, .licensed: true
    case .free, .trialOver, .updatesExpired: false
    }
  }

  init(store: Store, polar: Polar = .current, released: Date? = ProController.releaseDate) {
    self.store = store
    self.polar = polar
    self.released = released
    refresh()
  }

  /// Set by scripts/release.sh; empty in development builds.
  static var releaseDate: Date? {
    guard let text = Bundle.main.object(forInfoDictionaryKey: "FuretReleaseDate") as? String, !text.isEmpty
    else { return nil }
    return try? Date.ISO8601FormatStyle().year().month().day().parse(text)
  }

  func refresh() {
    let previous = status
    do {
      status = try store.proStatus(released: released.map { Int64($0.timeIntervalSince1970) })
    } catch {
      log.error("cannot read Furet Pro's status: \(FileOperations.message(error), privacy: .public)")
    }
    if status != previous { NotificationCenter.default.post(name: Self.didChange, object: self) }
  }

  // MARK: Trial

  /// Furet is in use today: a day of the trial, if it runs.
  func recordUse(on date: Date = .now) {
    try? store.recordUse(today: Self.day(date))
    refresh()
  }

  func startTrial(on date: Date = .now) {
    do {
      try store.startTrial(today: Self.day(date))
    } catch {
      log.error("cannot start the trial: \(FileOperations.message(error), privacy: .public)")
    }
    refresh()
  }

  /// The local date, which a day of use is counted in.
  static func day(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }

  // MARK: License

  func activate(_ key: String, now: Date = .now) async throws {
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    let label = Host.current().localizedName ?? "Mac"
    let activation = try await polar.activate(key: key, label: label, send: send)
    try store.setLicense(
      license: LicenseRecord(
        key: key,
        activation: activation.id,
        purchased: Int64(activation.licenseKey.createdAt.timeIntervalSince1970),
        validated: Int64(now.timeIntervalSince1970)
      )
    )
    refresh()
  }

  /// Frees this Mac's activation, for another Mac to use.
  func deactivate() async throws {
    guard let license = try store.license() else { return }
    do {
      try await polar.deactivate(key: license.key, activation: license.activation, send: send)
    } catch Polar.Failure.invalidKey {
      // Already gone on Polar's side: forgetting it here is all that is left.
    }
    try store.setLicense(license: nil)
    refresh()
  }

  /// Asks Polar about the key once a week. A key Polar no longer knows (refunded, deactivated
  /// elsewhere) is forgotten; without network, the license stays as it is.
  func validateIfNeeded(now: Date = .now) async {
    guard store.licenseNeedsValidation(now: Int64(now.timeIntervalSince1970)),
      var license = try? store.license()
    else { return }
    do {
      let key = try await polar.validate(key: license.key, activation: license.activation, send: send)
      license.purchased = Int64(key.createdAt.timeIntervalSince1970)
      license.validated = Int64(now.timeIntervalSince1970)
      try store.setLicense(license: license)
    } catch Polar.Failure.invalidKey {
      log.info("the license key was revoked")
      try? store.setLicense(license: nil)
    } catch {
      log.info("cannot check the license now: \(error.localizedDescription, privacy: .public)")
    }
    refresh()
  }

  // MARK: Features

  /// Whether `feature` works now; when it doesn't, the Furet Pro window says how to get it.
  func unlock(_ feature: ProFeature) -> Bool {
    if unlocked { return true }
    ProWindowController.show(self)
    return false
  }

  func buy() {
    if let checkout = polar.checkout { NSWorkspace.shared.open(checkout) }
  }
}
