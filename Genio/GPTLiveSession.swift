import Foundation
import GenioCore

/// Owns the WebRTC peer and one short HTTPS exchange with a trusted broker.
/// No OpenAI key is stored on the phone.
@MainActor
final class GPTLiveSession {
  private enum State { case connecting, configuring, ready, closing, closed }
  private let transport: LiveRTCTransport
  private var wire: GPTLiveProtocol
  private var state = State.connecting
  private var negotiation: Task<Void, Never>?
  private var timeout: Task<Void, Never>?
  private var commands: Task<Void, Never>?

  var onReady: (() -> Void)?
  var onFailure: ((String) -> Void)?
  var onTranscript: ((_ text: String, _ fromUser: Bool) -> Void)?
  var onCall: ((FunctionCall) async -> FunctionResponse)?
  var lastVideoFrame: Date? { transport.lastVideoFrame }

  init(glasses: GlassesManager, activatedByCall: Bool, closeLook: Bool) {
    wire = GPTLiveProtocol(closeLook: closeLook)
    transport = LiveRTCTransport(glasses: glasses)
    transport.activatedByCall = activatedByCall
    transport.onMessage = { [weak self] data in self?.receive(data) }
    transport.onFailure = { [weak self] _ in self?.fail() }
  }

  func start(endpoint: URL, token: String, language: VoiceLanguage) {
    timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(35))
      if !Task.isCancelled { self?.fail() }
    }
    negotiation = Task { [weak self] in
      guard let self else { return }
      do {
        let offer = try await transport.makeOffer()
        try Task.checkCancellation()
        let answer = try await Self.answer(offer, language: language, endpoint: endpoint, token: token)
        try Task.checkCancellation()
        try await transport.applyAnswer(answer)
      } catch {
        if !Task.isCancelled { fail() }
      }
    }
  }

  private static func answer(_ offer: String, language: VoiceLanguage, endpoint: URL, token: String) async throws -> String {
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

  func append(_ kind: GPTLiveProtocol.Context, _ text: String) {
    guard state == .ready, !text.isEmpty else { return }
    guard let data = try? GPTLiveProtocol.append(kind, text: text), transport.send(data) else {
      fail()
      return
    }
  }

  private func receive(_ data: Data) {
    guard state != .closed, let event = wire.receive(data) else { return }
    if state == .closing {
      if event == .closed { finish() }
      return
    }
    switch event {
    case .started:
      guard state == .connecting else { return }
      state = .configuring
      transport.sessionStarted()
      guard let update = try? wire.configureTools(), transport.send(update) else { fail(); return }
    case .ready:
      guard state == .configuring else { return }
      timeout?.cancel()
      state = .ready
      onReady?()
    case .input(let text): onTranscript?(text, true)
    case .output(let text): onTranscript?(text, false)
    case .tools(let calls):
      guard state == .ready else { fail(); return }
      enqueue(calls)
    case .error, .closed: fail()
    }
  }

  /// Serialize task mutations across delegations. A slow photo does not
  /// block media or the receipt of other data-channel events.
  private func enqueue(_ calls: [FunctionCall]) {
    let previous = commands
    commands = Task { [weak self] in
      await previous?.value
      guard let self else { return }
      var results: [FunctionResponse] = []
      for call in calls {
        guard !Task.isCancelled, state == .ready, let onCall else { return }
        if wire.allows(call) {
          results.append(await onCall(call))
        } else {
          results.append(FunctionResponse(id: call.id, name: call.name, response: .object([
            "status": .string("refused"), "error": .string("Tool unavailable or invalid arguments."),
          ])))
        }
      }
      guard !Task.isCancelled, state == .ready else { return }
      guard let events = try? GPTLiveProtocol.results(results), events.allSatisfy(transport.send) else {
        fail()
        return
      }
    }
  }

  private func fail() {
    guard state != .closed, state != .closing else { return }
    let message = state == .ready ? String(localized: "GPT-Live connection ended.")
      : String(localized: "GPT-Live could not connect. Check the server and access token.")
    let notify = onFailure
    close()
    notify?(message)
  }

  func close() {
    guard state != .closed, state != .closing else { return }
    let started = state != .connecting
    state = .closing
    negotiation?.cancel()
    timeout?.cancel()
    commands?.cancel()
    onReady = nil
    onFailure = nil
    onTranscript = nil
    onCall = nil
    // Stop mic and video immediately. Only the data channel waits for session.closed.
    transport.silence()
    guard started, let data = try? GPTLiveProtocol.close(), transport.send(data) else { finish(); return }
    timeout = Task {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { finish() }
    }
  }

  private func finish() {
    state = .closed
    timeout?.cancel()
    transport.close()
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
