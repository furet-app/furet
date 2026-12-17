import Foundation

/// Polar, which sells Furet Pro and issues its license keys. The license-key endpoints are
/// public: the app sends only the key and the organization, never a token.
struct Polar: Sendable {
  let api: URL
  let organization: String
  /// The License Keys benefit of Furet Pro: a key from another product is refused.
  let benefit: String
  /// Polar's checkout link for Furet Pro.
  let checkout: URL?

  static let production = Polar(
    api: URL(string: "https://api.polar.sh")!,
    organization: "ec50a645-c03c-4e6a-996f-3d71597b32d7",
    benefit: "328baf0c-3ca9-4781-9b83-7138a46673c1",
    checkout: URL(string: "https://buy.polar.sh/polar_cl_iP3b9kiR87ujX8ged41RaSUSbuheZiPshrMOu48RyBd")
  )

  static let sandbox = Polar(
    api: URL(string: "https://sandbox-api.polar.sh")!,
    organization: "2b14f94f-d6bf-4e34-adc0-8e2d68cd50c7",
    benefit: "63e2fee7-1673-4f2c-974a-7d0f89e0d062",
    checkout: URL(
      string:
        "https://sandbox-api.polar.sh/v1/checkout-links/polar_cl_xDcLvni0WhIGux7E0iNDSzIQ96fpasWzC6ckk2csm4O/redirect")
  )

  /// Development builds buy and activate in Polar's sandbox.
  static var current: Polar {
    #if DEBUG
      sandbox
    #else
      production
    #endif
  }

  var isConfigured: Bool { !organization.isEmpty && !benefit.isEmpty }

  /// What Polar says of a key.
  struct Key: Decodable, Sendable {
    let createdAt: Date
    let benefitId: String
  }

  struct Activation: Decodable, Sendable {
    let id: String
    let licenseKey: Key
  }

  enum Failure: LocalizedError {
    case notConfigured
    /// Polar doesn't know the key, or it was revoked.
    case invalidKey
    case otherProduct
    case refused(String)

    var errorDescription: String? {
      switch self {
      case .notConfigured: String(localized: "Furet Pro can't be activated in this version.", bundle: .module)
      case .invalidKey: String(localized: "This license key isn't valid.", bundle: .module)
      case .otherProduct: String(localized: "This license key is for another product.", bundle: .module)
      case .refused(let detail): detail
      }
    }
  }

  typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

  func activate(key: String, label: String, send: Send) async throws -> Activation {
    let activation: Activation = try await post(
      "activate",
      ["key": key, "organization_id": organization, "label": label],
      send: send
    )
    guard activation.licenseKey.benefitId == benefit else { throw Failure.otherProduct }
    return activation
  }

  func validate(key: String, activation: String, send: Send) async throws -> Key {
    try await post(
      "validate",
      ["key": key, "organization_id": organization, "activation_id": activation, "benefit_id": benefit],
      send: send
    )
  }

  func deactivate(key: String, activation: String, send: Send) async throws {
    let _: Empty = try await post(
      "deactivate",
      ["key": key, "organization_id": organization, "activation_id": activation],
      send: send
    )
  }

  private struct Empty: Decodable {}

  private func post<Response: Decodable>(_ action: String, _ body: [String: String], send: Send) async throws
    -> Response
  {
    guard isConfigured else { throw Failure.notConfigured }
    var request = URLRequest(url: api.appending(path: "v1/customer-portal/license-keys/\(action)"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response) = try await send(request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    switch status {
    case 204 where Response.self == Empty.self:
      return Empty() as! Response
    case 200..<300:
      return try Self.decoder.decode(Response.self, from: data)
    case 404:
      throw Failure.invalidKey
    default:
      let detail = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.detail
      throw Failure.refused(detail ?? HTTPURLResponse.localizedString(forStatusCode: status))
    }
  }

  private struct ErrorBody: Decodable {
    let detail: String?
  }

  private static let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    decoder.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
      guard let date = (try? precise.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text)) else {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text))
      }
      return date
    }
    return decoder
  }()
}
