import XCTest
@testable import GenioCore

@MainActor
private final class TestPeer: GPTLiveTransport {
  var onMessage: ((Data) -> Void)?
  var onFailure: ((String) -> Void)?
  var lastVideoFrame: Date?
  var answer: String?
  var started = false
  var silenced = false
  var closed = false
  var sent: [JSONValue] = []
  var types: [String] { sent.compactMap { $0["type"]?.stringValue } }

  func makeOffer() async throws -> String { "offer" }
  func applyAnswer(_ sdp: String) async throws { answer = sdp }
  func sessionStarted() { started = true }
  func silence() { silenced = true }
  func close() { closed = true }

  func send(_ data: Data) -> Bool {
    guard !closed, let object = try? JSONSerialization.jsonObject(with: data) else { return false }
    sent.append(JSONValue(any: object))
    return true
  }

  func receive(_ json: String) { onMessage?(Data(json.utf8)) }

  func ready() {
    receive(#"{"type":"session.started"}"#)
    receive(#"{"type":"session.updated","client_event_id":"genio_tools"}"#)
  }

  func request(_ name: String, arguments: String, callID: String = "c") throws {
    receive(#"{"type":"response.event","delegation_id":"d","event":{"type":"response.created","response":{"id":"r"}}}"#)
    let item = ["type": "function_call", "name": name, "call_id": callID, "arguments": arguments]
    let event: [String: Any] = ["type": "response.output_item.done", "item": item]
    onMessage?(try JSONSerialization.data(withJSONObject: [
      "type": "response.event", "delegation_id": "d", "event": event,
    ]))
    receive(#"{"type":"response.event","delegation_id":"d","event":{"type":"response.completed","response":{"id":"r","output":[]}}}"#)
  }
}

@MainActor
final class GPTLiveSessionTests: XCTestCase {
  private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTFail("Session did not reach expected state")
  }

  func testNegotiationTaskPlanAndGracefulHangup() async throws {
    let peer = TestPeer()
    let session = GPTLiveSession(transport: peer, closeLook: false)
    let engine = TaskEngine()
    let tools = TaskTools(engine: engine)
    var ready = false
    session.onReady = { ready = true }
    session.onCall = { tools.handle($0) }
    session.start { offer in
      XCTAssertEqual(offer, "offer")
      return "answer"
    }
    try await waitFor { peer.answer == "answer" }
    XCTAssertTrue(peer.sent.isEmpty)
    peer.receive(#"{"type":"session.started"}"#)
    XCTAssertTrue(peer.started)
    XCTAssertFalse(ready)
    XCTAssertEqual(peer.types, ["session.update"])
    peer.receive(#"{"type":"session.updated","client_event_id":"genio_tools"}"#)
    XCTAssertTrue(ready)
    try peer.request("create_task_plan", arguments: #"{"goal":"Moka","steps":["Acqua","Caffè","Chiudi"]}"#)
    try await waitFor { peer.types.last == "response.create" }
    XCTAssertEqual(engine.task?.goal, "Moka")
    XCTAssertEqual(peer.types, ["session.update", "response.item.create", "response.create"])
    session.close()
    XCTAssertTrue(peer.silenced)
    XCTAssertFalse(peer.closed)
    XCTAssertEqual(peer.types.last, "session.close")
    peer.receive(#"{"type":"session.closed"}"#)
    XCTAssertTrue(peer.closed)
  }

  func testDisabledPhotoNeverReachesCamera() async throws {
    let peer = TestPeer()
    let session = GPTLiveSession(transport: peer, closeLook: false)
    session.onCall = { _ in
      XCTFail("Unexpected access to the camera")
      return FunctionResponse(id: "c", name: "", response: .null)
    }
    peer.ready()
    try peer.request("look_closely", arguments: #"{"question":"Read the label"}"#)
    try await waitFor { peer.types.last == "response.create" }
    let output = try XCTUnwrap(peer.sent.dropFirst().first?["item"]?["output"]?.stringValue)
    XCTAssertTrue(output.contains("refused"))
    session.close()
    peer.receive(#"{"type":"session.closed"}"#)
  }

  func testStopDuringPhotoDiscardsLateResult() async throws {
    let peer = TestPeer()
    let session = GPTLiveSession(transport: peer, closeLook: true)
    var photo: CheckedContinuation<Void, Never>?
    var finished = false
    session.onCall = { call in
      await withCheckedContinuation { photo = $0 }
      finished = true
      return FunctionResponse(id: call.id, name: call.name, response: .string("late"))
    }
    peer.ready()
    try peer.request("look_closely", arguments: #"{"question":"Which part?"}"#)
    try await waitFor { photo != nil }
    session.close()
    photo?.resume()
    try await waitFor { finished }
    XCTAssertEqual(peer.types, ["session.update", "session.close"])
    peer.receive(#"{"type":"session.closed"}"#)
    XCTAssertTrue(peer.closed)
  }

  func testOneVisualConfirmationPerDelegation() async throws {
    let peer = TestPeer()
    let session = GPTLiveSession(transport: peer, closeLook: false)
    var executed = 0
    session.onCall = { call in
      executed += 1
      return FunctionResponse(id: call.id, name: call.name, response: .object([:]))
    }
    peer.ready()
    let args = #"{"step_number":1,"evidence":"Filter removed"}"#
    try peer.request("propose_step_completion", arguments: args, callID: "no_view")
    try await waitFor { peer.sent.count == 3 }
    XCTAssertEqual(executed, 0)
    peer.lastVideoFrame = Date().addingTimeInterval(-1)
    try peer.request("propose_step_completion", arguments: args, callID: "first")
    try await waitFor { peer.sent.count == 5 }
    peer.lastVideoFrame = Date()
    try peer.request("report_observation",
                     arguments: #"{"step_number":1,"verdict":"completed","kind":"info","evidence":"Same filter"}"#,
                     callID: "continuation")
    try await waitFor { peer.sent.count == 7 }
    XCTAssertEqual(executed, 1)
    session.close()
    peer.receive(#"{"type":"session.closed"}"#)
  }

  func testRecoverableErrorKeepsCallOpen() {
    let peer = TestPeer()
    let session = GPTLiveSession(transport: peer, closeLook: false)
    var interrupted = false
    session.onInterruption = { interrupted = true }
    peer.ready()
    peer.receive(#"{"type":"error","error":{"code":null}}"#)
    XCTAssertTrue(interrupted)
    XCTAssertFalse(peer.silenced)
    session.append(.thinking, "A new task")
    XCTAssertEqual(peer.types.last, "session.thinking.append")
    session.close()
    peer.receive(#"{"type":"session.closed"}"#)
  }

  func testRejectedExchangeAndSessionErrorsStopMedia() async throws {
    let peer = TestPeer()
    let session = GPTLiveSession(transport: peer, closeLook: false)
    var failure: GPTLiveSession.Failure?
    session.onFailure = { failure = $0 }
    session.start { _ in throw URLError(.badServerResponse) }
    try await waitFor { peer.closed }
    XCTAssertTrue(peer.silenced)
    XCTAssertEqual(failure, .connection)
    XCTAssertNil(peer.answer)

    let other = TestPeer()
    let live = GPTLiveSession(transport: other, closeLook: false)
    live.onFailure = { failure = $0 }
    other.ready()
    other.receive(#"{"type":"error","error":{"code":"responses_validation_failed"}}"#)
    XCTAssertTrue(other.silenced)
    XCTAssertEqual(failure, .ended)
    other.receive(#"{"type":"session.closed"}"#)
    XCTAssertTrue(other.closed)
  }
}
