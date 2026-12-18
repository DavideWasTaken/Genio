/// The UI and calls started from the glasses must use the same default.
public enum LiveProvider: String, Sendable {
  case openAI, gemini

  public static let defaultProvider: Self = .openAI

  public init(savedValue: String?) {
    self = savedValue.flatMap(Self.init(rawValue:)) ?? Self.defaultProvider
  }
}
