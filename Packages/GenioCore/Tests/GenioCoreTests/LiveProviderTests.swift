import XCTest
import GenioCore

final class LiveProviderTests: XCTestCase {
  func testFreshInstallAndUpgradeWithoutASelectionUseGPTLive() {
    XCTAssertEqual(LiveProvider.defaultProvider, .openAI)
    XCTAssertEqual(LiveProvider(savedValue: nil), .openAI)
    XCTAssertEqual(LiveProvider(savedValue: ""), .openAI)
    XCTAssertEqual(LiveProvider(savedValue: "unknown"), .openAI)
  }

  func testExplicitChoiceSurvivesUpgrade() {
    XCTAssertEqual(LiveProvider(savedValue: "gemini"), .gemini)
    XCTAssertEqual(LiveProvider(savedValue: "openAI"), .openAI)
  }
}
