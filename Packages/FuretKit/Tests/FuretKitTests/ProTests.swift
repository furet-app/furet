import Foundation
import FuretCore
import Testing

@testable import FuretKit

/// Furet Pro against a Polar that answers from the test.
struct ProTests {
  private nonisolated final class Requests: @unchecked Sendable {
    var paths: [String] = []
    var bodies: [[String: String]] = []
  }

  private let polar = Polar(
    api: URL(string: "https://polar.test")!,
    organization: "org",
    benefit: "furet-pro",
    checkout: nil
  )

  /// A controller whose Polar answers `status` with `body`, or fails without network.
  private func pro(
    _ status: Int?, _ body: String = "", released: Date? = nil, requests: Requests = Requests()
  ) throws -> ProController {
    let pro = ProController(store: try Store.inMemory(), polar: polar, released: released)
    pro.send = { request in
      requests.paths.append(request.url?.path() ?? "")
      requests.bodies.append(try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data()))
      guard let status else { throw URLError(.notConnectedToInternet) }
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (Data(body.utf8), response)
    }
    return pro
  }

  private static let activation = """
    {"id": "act-1", "license_key_id": "k", "label": "Mac", "created_at": "2026-12-17T10:00:00.123456Z",
     "license_key": {"id": "k", "created_at": "2026-12-17T09:59:00Z", "benefit_id": "furet-pro", "status": "granted"}}
    """

  @Test func theTrialUnlocksProForFourteenDaysOfUse() throws {
    let pro = try pro(nil)
    #expect(pro.status == .free && !pro.unlocked)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    pro.startTrial(on: start)
    #expect(pro.status == .trial(daysLeft: 14) && pro.unlocked)
    pro.recordUse(on: start.addingTimeInterval(3600))
    #expect(pro.status == .trial(daysLeft: 14))
    for day in 1...14 { pro.recordUse(on: start.addingTimeInterval(Double(day) * 86_400 * 2)) }
    #expect(pro.status == .trialOver && !pro.unlocked)
  }

  @Test func activatesAKeyOfFuretPro() async throws {
    let requests = Requests()
    let pro = try pro(200, Self.activation, requests: requests)
    try await pro.activate("  FURET-KEY \n", now: Date(timeIntervalSince1970: 1_900_000_000))

    #expect(requests.paths == ["/v1/customer-portal/license-keys/activate"])
    #expect(requests.bodies.first?["key"] == "FURET-KEY" && requests.bodies.first?["organization_id"] == "org")
    let license = try #require(try pro.store.license())
    #expect(license.activation == "act-1")
    #expect(license.purchased == Int64(try Date("2026-12-17T09:59:00Z", strategy: .iso8601).timeIntervalSince1970))
    guard case .licensed = pro.status else {
      Issue.record("not licensed: \(pro.status)")
      return
    }
  }

  @Test func refusesKeysOfOtherProductsAndUnknownKeys() async throws {
    let other = try pro(200, Self.activation.replacingOccurrences(of: "furet-pro", with: "reviu"))
    await #expect(throws: Polar.Failure.self) { try await other.activate("KEY") }
    #expect(try other.store.license() == nil)

    let unknown = try pro(404, #"{"error": "ResourceNotFound", "detail": "Not found"}"#)
    await #expect(throws: Polar.Failure.self) { try await unknown.activate("KEY") }

    let full = try pro(403, #"{"error": "NotPermitted", "detail": "License key activation limit already reached"}"#)
    do {
      try await full.activate("KEY")
    } catch {
      #expect(error.localizedDescription == "License key activation limit already reached")
    }
  }

  @Test func aRevokedKeyIsForgottenButNotWithoutNetwork() async throws {
    let license = LicenseRecord(key: "KEY", activation: "act-1", purchased: 0, validated: 0)

    let offline = try pro(nil)
    try offline.store.setLicense(license: license)
    await offline.validateIfNeeded()
    #expect(try offline.store.license() == license)

    let revoked = try pro(404)
    try revoked.store.setLicense(license: license)
    await revoked.validateIfNeeded()
    #expect(try revoked.store.license() == nil)
    #expect(revoked.status == .free)

    let requests = Requests()
    let valid = try pro(200, #"{"created_at": "2026-12-17T09:59:00Z", "benefit_id": "furet-pro"}"#, requests: requests)
    try valid.store.setLicense(license: license)
    await valid.validateIfNeeded(now: Date(timeIntervalSince1970: 1_900_000_000))
    #expect(requests.bodies.first?["benefit_id"] == "furet-pro")
    #expect(try valid.store.license()?.validated == 1_900_000_000)
    await valid.validateIfNeeded(now: Date(timeIntervalSince1970: 1_900_000_100))
    #expect(requests.paths.count == 1)
  }

  @Test func aLicenseCoversTheReleasesOfItsFirstYear() throws {
    let later = Date(timeIntervalSince1970: 400 * 86_400)
    let pro = try pro(nil, released: later)
    try pro.store.setLicense(license: LicenseRecord(key: "KEY", activation: "a", purchased: 0, validated: 0))
    pro.refresh()
    #expect(pro.status == .updatesExpired(updatesUntil: 365 * 86_400) && !pro.unlocked)
  }

  @Test func deactivatingFreesThisMac() async throws {
    let requests = Requests()
    let pro = try pro(204, requests: requests)
    try pro.store.setLicense(license: LicenseRecord(key: "KEY", activation: "act-1", purchased: 0, validated: 0))
    try await pro.deactivate()
    #expect(requests.paths == ["/v1/customer-portal/license-keys/deactivate"])
    #expect(requests.bodies.first?["activation_id"] == "act-1")
    #expect(try pro.store.license() == nil)
  }

  @Test func withoutPolarSettingsNothingIsSent() async throws {
    let requests = Requests()
    let unset = Polar(api: polar.api, organization: "", benefit: "", checkout: nil)
    let pro = ProController(store: try Store.inMemory(), polar: unset, released: nil)
    pro.send = { request in
      requests.paths.append(request.url?.path() ?? "")
      throw URLError(.badURL)
    }
    await #expect(throws: Polar.Failure.self) { try await pro.activate("KEY") }
    #expect(requests.paths.isEmpty)
  }
}
