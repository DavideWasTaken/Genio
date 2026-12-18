import Foundation

/// A single HTTPS exchange with the private server. No OpenAI key is stored on the phone.
enum GPTLiveBroker {
  static func answer(_ offer: String, language: VoiceLanguage, endpoint: URL, token: String) async throws -> String {
    var request = URLRequest(url: endpoint, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(["sdp": offer, "language": language.rawValue])
    let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 201, data.count <= 65536,
          let sdp = try JSONDecoder().decode([String: String].self, from: data)["sdp"],
          sdp.hasPrefix("v=0"), sdp.contains("\nm=audio "), !sdp.contains("\0") else {
      throw URLError(.badServerResponse)
    }
    return sdp
  }
}

/// Do not forward the bearer token or the SDP offer to a redirect target.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}
