import Foundation
import Security

/// The Gemini key and the GPT-Live broker credentials stay on this device.
enum Keychain {
  // The service name is kept from the first version.
  private static let service = "genio.anthropic"

  static var geminiKey: String? { string("geminiApiKey") }

  static func saveGeminiKey(_ key: String) -> Bool {
    set(Data(key.utf8), for: "geminiApiKey")
  }

  static func string(_ account: String) -> String? {
    data(account).flatMap { String(data: $0, encoding: .utf8) }
  }

  static func data(_ account: String) -> Data? {
    var query = baseQuery(account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
    return item as? Data
  }

  /// Update in place so a failed write preserves the last saved credential.
  static func set(_ value: Data?, for account: String) -> Bool {
    let query = baseQuery(account)
    guard let value, !value.isEmpty else {
      let result = SecItemDelete(query as CFDictionary)
      return result == errSecSuccess || result == errSecItemNotFound
    }
    let changes: [String: Any] = [
      kSecValueData as String: value,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let result = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    guard result == errSecItemNotFound else { return result == errSecSuccess }
    let item = query.merging(changes) { _, value in value }
    return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
  }

  private static func baseQuery(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
  }
}
