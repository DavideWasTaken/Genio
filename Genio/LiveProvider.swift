import Foundation

enum LiveProvider: String {
  case gemini, openAI

  static let selectionKey = "liveProvider"
  static let coachOptInKey = "openAIUsesGeminiCoach"

  var displayName: String {
    switch self {
    case .gemini: return "Gemini Live"
    case .openAI: return "GPT-Live 1.2"
    }
  }

  static var current: LiveProvider {
    LiveProvider(rawValue: UserDefaults.standard.string(forKey: selectionKey) ?? "") ?? .gemini
  }

  var isConfigured: Bool {
    switch self {
    case .gemini: return !(Keychain.geminiKey ?? "").isEmpty
    case .openAI: return Self.openAIConfiguration != nil
    }
  }

  static var usesGeminiCoach: Bool {
    current == .gemini || (UserDefaults.standard.bool(forKey: coachOptInKey) && gemini.isConfigured)
  }

  // Store the URL and the token as one Keychain item. A failed update must
  // never pair the old secret with a new server, even across app restarts.
  private struct Broker: Codable {
    let endpoint: String
    let token: String
  }

  private static let brokerAccount = "openAISessionBroker"

  static var openAIConfiguration: (endpoint: URL, token: String)? {
    guard let data = Keychain.data(brokerAccount),
          let broker = try? JSONDecoder().decode(Broker.self, from: data),
          let endpoint = validatedEndpoint(broker.endpoint),
          validToken(broker.token) else { return nil }
    return (endpoint, broker.token)
  }

  static var openAIEndpoint: URL? { openAIConfiguration?.endpoint }
  static var openAIToken: String? { openAIConfiguration?.token }

  static func validatedEndpoint(_ input: String) -> URL? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let parts = URLComponents(string: value, encodingInvalidCharacters: false),
          parts.scheme?.lowercased() == "https",
          let host = parts.host, !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          parts.percentEncodedPath == "/api/session",
          (1...65535).contains(parts.port ?? 443) else { return nil }
    return parts.url
  }

  static func validToken(_ token: String) -> Bool {
    // The app accepts a broker bearer token only. OpenAI API keys stay on the server.
    !token.lowercased().hasPrefix("sk-") && !token.hasPrefix("AIza")
      && token.range(of: #"^[A-Za-z0-9._~+/-]{32,256}={0,2}\z"#, options: .regularExpression) != nil
  }

  static func saveBroker(endpoint: String, token: String) -> Bool {
    guard let url = validatedEndpoint(endpoint), validToken(token),
          let data = try? JSONEncoder().encode(Broker(endpoint: url.absoluteString, token: token))
    else { return false }
    return Keychain.set(data, for: brokerAccount)
  }

  static func removeBroker() -> Bool {
    Keychain.set(nil, for: brokerAccount)
  }
}
