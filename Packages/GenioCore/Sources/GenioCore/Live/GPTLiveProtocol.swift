import Foundation

/// GPT-Live commands and events on the ordered oai-events channel. Audio
/// and video use WebRTC tracks. The broker has already started the session.
public struct GPTLiveProtocol {
  public enum Event: Equatable {
    case started, ready, closed, error, toolConfigurationError
    case input(String), output(String)
    case tools(delegation: String, [FunctionCall])
  }

  public enum Context: String {
    case instructions, thinking, commentary
  }

  private struct Response {
    let id: String
    var calls: [FunctionCall] = []
  }

  private static let updateID = "genio_tools"
  private var pending: [String: Response] = [:]
  private var seenCalls: Set<String> = []
  private let declarations: [FunctionDeclaration]

  public init(closeLook: Bool) {
    declarations = TaskTools.declarations.filter {
      closeLook || $0.name != TaskTools.Name.lookClosely.rawValue
    }
  }

  /// Update only the tools. Keep the model and instructions from the server.
  public func configureTools() throws -> Data {
    var tools: [[String: Any]] = [["type": "web_search"]]
    for declaration in declarations {
      let parameters = declaration.parameters ?? .object(properties: [], required: [])
      tools.append([
        "type": "function", "name": declaration.name, "description": declaration.description,
        "parameters": parameters.responsesSchema, "strict": false,
      ])
    }
    return try Self.command("session.update", id: Self.updateID, fields: [
      "session": ["delegation": ["type": "responses", "responses": [
        "parallel_tool_calls": false, "tools": tools,
      ]]],
    ])
  }

  /// Check the same declarations we advertised. In particular, never
  /// execute a camera command or an opted-out close look on bad arguments.
  public func allows(_ call: FunctionCall) -> Bool {
    guard let declaration = declarations.first(where: { $0.name == call.name }) else { return false }
    let schema = declaration.parameters ?? .object(properties: [], required: [])
    return schema.accepts(call.args)
  }

  public static func append(_ kind: Context, text: String) throws -> Data {
    // Stay below the 500-token per-append limit even with arbitrary Unicode.
    let content = String(decoding: text.utf8.prefix(480), as: UTF8.self)
    return try command("session.\(kind.rawValue).append", fields: [
      "delegation_id": NSNull(), "content": content,
    ])
  }

  /// Results are separate items. A single continuation follows the entire batch.
  public static func results(_ responses: [FunctionResponse]) throws -> [Data] {
    guard !responses.isEmpty else { return [] }
    var events = try responses.map { response -> Data in
      let output = try JSONSerialization.data(withJSONObject: response.response.any, options: .fragmentsAllowed)
      return try command("response.item.create", fields: [
        "item": ["type": "function_call_output", "call_id": response.id,
                 "output": String(decoding: output, as: UTF8.self)],
      ])
    }
    events.append(try command("response.create"))
    return events
  }

  public static func close() throws -> Data { try command("session.close") }

  private static func command(_ type: String, id: String = UUID().uuidString,
                              fields: [String: Any] = [:]) throws -> Data {
    var payload = fields
    payload["event_id"] = id
    payload["type"] = type
    return try JSONSerialization.data(withJSONObject: payload)
  }

  public mutating func receive(_ data: Data) -> Event? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let type = json["type"] as? String else { return nil }
    switch type {
    case "session.started": return .started
    case "session.updated":
      return json["client_event_id"] as? String == Self.updateID ? .ready : nil
    case "session.input_transcript.delta": return (json["delta"] as? String).map(Event.input)
    case "session.output_transcript.delta": return (json["delta"] as? String).map(Event.output)
    case "session.closed": return .closed
    case "error":
      let error = json["error"] as? [String: Any]
      if error?["code"] as? String == "responses_validation_failed"
        || error?["client_event_id"] as? String == Self.updateID {
        return .toolConfigurationError
      }
      return .error
    case "response.event":
      guard let delegation = json["delegation_id"] as? String, !delegation.isEmpty,
            let event = json["event"] as? [String: Any] else { return nil }
      return receiveResponse(event, delegation: delegation)
    default: return nil
    }
  }

  /// Responses lifecycle events have empty output. Accumulate *completed*
  /// items per delegation and wait for the corresponding successful response.
  private mutating func receiveResponse(_ event: [String: Any], delegation: String) -> Event? {
    let id = (event["response"] as? [String: Any])?["id"] as? String
    switch event["type"] as? String {
    case "response.created":
      if let id, !id.isEmpty, pending[delegation]?.id != id {
        pending[delegation] = Response(id: id)
      }
    case "response.output_item.done":
      guard pending[delegation] != nil,
            let item = event["item"] as? [String: Any], item["type"] as? String == "function_call",
            let callID = item["call_id"] as? String, !callID.isEmpty,
            seenCalls.insert(callID).inserted else { return nil }
      let args = (item["arguments"] as? String).flatMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8))
      }
      pending[delegation]?.calls.append(FunctionCall(
        id: callID, name: item["name"] as? String ?? "", args: JSONValue(any: args)))
    case "response.completed", "response.failed", "response.cancelled", "response.incomplete":
      guard let id, pending[delegation]?.id == id,
            let response = pending.removeValue(forKey: delegation),
            event["type"] as? String == "response.completed", !response.calls.isEmpty else { return nil }
      return .tools(delegation: delegation, response.calls)
    default: break
    }
    return nil
  }
}

private extension Schema {
  var responsesSchema: [String: Any] {
    var result = json
    result["type"] = (result["type"] as? String)?.lowercased()
    switch self {
    case .object(let properties, _):
      result["properties"] = Dictionary(uniqueKeysWithValues: properties.map { ($0.0, $0.1.responsesSchema) })
      result["additionalProperties"] = false
    case .array(_, let items, _, _): result["items"] = items.responsesSchema
    default: break
    }
    return result
  }

  func accepts(_ value: JSONValue) -> Bool {
    switch (self, value) {
    case (.string(_, let choices), .string(let text)): return choices?.contains(text) ?? true
    case (.integer, .number(let n)): return n >= 1 && n <= Double(PlanRules.maxSteps) && n.rounded() == n
    case (.boolean, .bool): return true
    case (.array(_, let item, _, _), .array(let array)): return array.allSatisfy(item.accepts)
    case (.object(let properties, let required), .object(let object)):
      let allowed = Dictionary(uniqueKeysWithValues: properties)
      return required.allSatisfy { object[$0] != nil }
        && object.allSatisfy { allowed[$0.key]?.accepts($0.value) == true }
    default: return false
    }
  }
}
