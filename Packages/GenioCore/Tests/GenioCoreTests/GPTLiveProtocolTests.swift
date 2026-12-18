import Foundation
import XCTest
@testable import GenioCore

final class GPTLiveProtocolTests: XCTestCase {
  private func decode(_ data: Data) throws -> JSONValue {
    JSONValue(any: try JSONSerialization.jsonObject(with: data))
  }

  func testToolUpdatePreservesSearchAndOptionalArguments() throws {
    let wire = GPTLiveProtocol(closeLook: false)
    let command = try decode(wire.configureTools())
    XCTAssertEqual(command["type"], .string("session.update"))
    let config = try XCTUnwrap(command["session"]?["delegation"]?["responses"])
    XCTAssertNil(config["model"])
    XCTAssertEqual(config["parallel_tool_calls"], .bool(false))
    let tools = try XCTUnwrap(config["tools"]?.arrayValue)
    XCTAssertEqual(tools.first?["type"], .string("web_search"))
    XCTAssertFalse(tools.contains { $0["name"] == .string("look_closely") })
    let plan = try XCTUnwrap(tools.first { $0["name"] == .string("create_task_plan") })
    XCTAssertEqual(plan["strict"], .bool(false))
    let schema = try XCTUnwrap(plan["parameters"])
    XCTAssertEqual(schema["required"], .array([.string("goal"), .string("steps")]))
    XCTAssertEqual(schema["properties"]?["steps"]?["items"]?["type"], .string("string"))
    XCTAssertEqual(schema["properties"]?["replace_current"]?["type"], .string("boolean"))
    XCTAssertEqual(schema["additionalProperties"], .bool(false))
  }

  func testLifecycleAndTranscripts() throws {
    var wire = GPTLiveProtocol(closeLook: false)
    XCTAssertEqual(wire.receive(Data(#"{"type":"session.started"}"#.utf8)), .started)
    XCTAssertNil(wire.receive(Data(#"{"type":"session.updated","client_event_id":"other"}"#.utf8)))
    XCTAssertEqual(wire.receive(Data(#"{"type":"session.updated","client_event_id":"genio_tools"}"#.utf8)), .ready)
    XCTAssertEqual(wire.receive(Data(#"{"type":"session.input_transcript.delta","delta":" fatto"}"#.utf8)), .input(" fatto"))
    XCTAssertEqual(wire.receive(Data(#"{"type":"session.output_transcript.delta","delta":"Bene"}"#.utf8)), .output("Bene"))
    XCTAssertEqual(wire.receive(Data(#"{"type":"error","error":{"code":"responses_validation_failed"}}"#.utf8)), .toolConfigurationError)
    XCTAssertEqual(wire.receive(Data(#"{"type":"session.closed"}"#.utf8)), .closed)
    XCTAssertEqual(try decode(GPTLiveProtocol.close())["type"], .string("session.close"))
  }

  func testCallsAreGroupedByDelegationAndRunOnceOnSuccess() throws {
    var wire = GPTLiveProtocol(closeLook: false)
    func feed(_ delegation: String, _ type: String, _ id: String) throws -> GPTLiveProtocol.Event? {
      let event: [String: Any] = [
        "type": "response." + type, "response": ["id": id, "output": []] as [String: Any],
        "item": ["type": "function_call", "call_id": id, "name": "get_task_state", "arguments": "{}"],
      ]
      return wire.receive(try JSONSerialization.data(withJSONObject: [
        "type": "response.event", "delegation_id": delegation, "event": event,
      ]))
    }
    XCTAssertNil(try feed("a", "created", "r1"))
    XCTAssertNil(try feed("b", "created", "r2"))
    XCTAssertNil(try feed("a", "function_call_arguments.done", "draft"))
    XCTAssertNil(try feed("a", "output_item.done", "c1"))
    XCTAssertNil(try feed("b", "output_item.done", "c2"))
    XCTAssertNil(try feed("a", "output_item.done", "c1"))
    XCTAssertNil(try feed("b", "cancelled", "r2"))
    XCTAssertNil(try feed("b", "completed", "r2"))
    XCTAssertNil(try feed("a", "completed", "stale"))
    XCTAssertEqual(try feed("a", "completed", "r1"), .tools(delegation: "a", [
      FunctionCall(id: "c1", name: "get_task_state", args: .object([:])),
    ]))
    XCTAssertNil(try feed("a", "completed", "r1"))
  }

  func testRejectsMalformedCallsAndOptedOutPhotoTool() {
    let wire = GPTLiveProtocol(closeLook: false)
    let photo = FunctionCall(id: "1", name: "look_closely", args: .object(["question": .string("Size?")]))
    XCTAssertFalse(wire.allows(photo))
    XCTAssertTrue(GPTLiveProtocol(closeLook: true).allows(photo))
    XCTAssertFalse(wire.allows(FunctionCall(id: "2", name: "turn_off_camera", args: .null)))
    XCTAssertFalse(wire.allows(FunctionCall(id: "3", name: "turn_on_camera", args: .object([:]))))
    XCTAssertFalse(wire.allows(FunctionCall(id: "4", name: "user_confirmed_step", args: .object([
      "step_number": .number(1e40), "user_words": .string("fatto"),
    ]))))
    XCTAssertTrue(wire.allows(FunctionCall(id: "5", name: "get_task_state", args: .object([:]))))
  }

  func testResultsAreJSONStringItemsThenOneContinuation() throws {
    let results = try GPTLiveProtocol.results(["a", "b"].map {
      FunctionResponse(id: $0, name: "get_task_state", response: .object(["status": .string("accepted")]))
    }).map(decode)
    XCTAssertEqual(results.count, 3)
    XCTAssertEqual(results[0]["type"], .string("response.item.create"))
    XCTAssertEqual(results[0]["item"]?["type"], .string("function_call_output"))
    XCTAssertEqual(results[0]["item"]?["call_id"], .string("a"))
    XCTAssertEqual(results[1]["item"]?["call_id"], .string("b"))
    let text = try XCTUnwrap(results[0]["item"]?["output"]?.stringValue)
    XCTAssertEqual(try decode(Data(text.utf8))["status"], .string("accepted"))
    XCTAssertEqual(results.last?["type"], .string("response.create"))
    XCTAssertNil(results.last?["response"])
    XCTAssertTrue(try GPTLiveProtocol.results([]).isEmpty)
  }

  func testSessionContextIsBoundedAndIndependentOfDelegation() throws {
    let command = try decode(GPTLiveProtocol.append(.thinking, text: String(repeating: "à", count: 800)))
    XCTAssertEqual(command["type"], .string("session.thinking.append"))
    XCTAssertEqual(command["delegation_id"], .null)
    XCTAssertLessThanOrEqual(try XCTUnwrap(command["content"]?.stringValue).utf8.count, 500)
  }
}
