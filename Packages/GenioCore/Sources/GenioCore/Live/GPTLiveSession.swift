import Foundation

/// WebRTC is supplied by the app. The core can drive the same call lifecycle
/// with a scripted transport in tests, without a microphone or API key.
@MainActor
public protocol GPTLiveTransport: AnyObject {
  var onMessage: ((Data) -> Void)? { get set }
  var onFailure: ((String) -> Void)? { get set }
  var lastVideoFrame: Date? { get }
  func makeOffer() async throws -> String
  func applyAnswer(_ sdp: String) async throws
  func send(_ data: Data) -> Bool
  func sessionStarted()
  func silence()
  func close()
}

@MainActor
public final class GPTLiveSession {
  public enum Failure { case connection, ended }
  private enum State { case connecting, configuring, ready, closing, closed }
  private let transport: GPTLiveTransport
  private var wire: GPTLiveProtocol
  private var state = State.connecting
  private var negotiation: Task<Void, Never>?
  private var timeout: Task<Void, Never>?
  private var commands: Task<Void, Never>?
  private var visualConfirmations: Set<String> = []
  private var confirmationFrame: Date?

  public var onInterruption: (() -> Void)?
  public var onReady: (() -> Void)?
  public var onFailure: ((Failure) -> Void)?
  public var onTranscript: ((_ text: String, _ fromUser: Bool) -> Void)?
  public var onCall: ((FunctionCall) async -> FunctionResponse)?
  public var lastVideoFrame: Date? { transport.lastVideoFrame }

  public init(transport: GPTLiveTransport, closeLook: Bool) {
    wire = GPTLiveProtocol(closeLook: closeLook)
    self.transport = transport
    transport.onMessage = { [weak self] data in self?.receive(data) }
    transport.onFailure = { [weak self] _ in self?.fail() }
  }

  public func start(exchange: @escaping (String) async throws -> String) {
    guard state == .connecting, negotiation == nil else { return }
    timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(35))
      if !Task.isCancelled { self?.fail() }
    }
    negotiation = Task { [weak self] in
      guard let self else { return }
      do {
        let offer = try await transport.makeOffer()
        try Task.checkCancellation()
        let answer = try await exchange(offer)
        try Task.checkCancellation()
        try await transport.applyAnswer(answer)
      } catch {
        if !Task.isCancelled { fail() }
      }
    }
  }

  public func append(_ kind: GPTLiveProtocol.Context, _ text: String) {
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
    case .tools(let delegation, let calls):
      guard state == .ready else { fail(); return }
      enqueue(calls, delegation: delegation)
    case .error:
      // Nonfatal command rejections and interrupted speech leave the call
      // open. Never log server messages, which may contain private content.
      if state == .ready { onInterruption?() } else { fail() }
    case .toolConfigurationError, .closed: fail()
    }
  }

  /// Serialize task mutations across delegations. A slow photo does not
  /// block media or the receipt of other data-channel events.
  private func enqueue(_ calls: [FunctionCall], delegation: String) {
    let previous = commands
    commands = Task { [weak self] in
      await previous?.value
      guard let self else { return }
      var results: [FunctionResponse] = []
      for call in calls {
        guard !Task.isCancelled, state == .ready, let onCall else { return }
        if let reason = refusal(call, delegation: delegation) {
          results.append(FunctionResponse(id: call.id, name: call.name, response: .object([
            "status": .string("refused"), "error": .string(reason),
          ])))
        } else {
          results.append(await onCall(call))
        }
      }
      guard !Task.isCancelled, state == .ready else { return }
      guard let events = try? GPTLiveProtocol.results(results), events.allSatisfy(transport.send) else {
        fail()
        return
      }
    }
  }

  private func refusal(_ call: FunctionCall, delegation: String) -> String? {
    guard wire.allows(call) else { return "Tool unavailable or invalid arguments." }
    let completion = call.name == TaskTools.Name.proposeStepCompletion.rawValue
    guard completion || call.name == TaskTools.Name.reportObservation.rawValue else { return nil }
    guard let frame = transport.lastVideoFrame, Date().timeIntervalSince(frame) < 3 else {
      return "No current camera view."
    }
    // A continuation can reuse the same sampled images for the entire
    // delegation. Only a separate look may add a second confirmation.
    if completion || call.args["verdict"]?.stringValue == StepVerdict.completed.rawValue {
      guard frame != confirmationFrame, visualConfirmations.insert(delegation).inserted else {
        return "Wait for a new view and a separate visual check."
      }
      confirmationFrame = frame
    }
    return nil
  }

  private func fail() {
    guard state != .closed, state != .closing else { return }
    let reason: Failure = state == .ready ? .ended : .connection
    let notify = onFailure
    close()
    notify?(reason)
  }

  public func close() {
    guard state != .closed, state != .closing else { return }
    let started = state != .connecting
    state = .closing
    negotiation?.cancel()
    timeout?.cancel()
    commands?.cancel()
    onInterruption = nil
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
