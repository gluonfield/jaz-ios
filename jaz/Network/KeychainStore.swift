import Foundation
import os
import Security

private let keychainLog = Logger(subsystem: "jaz.ios", category: "Keychain")

enum KeychainStore {
    static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                keychainLog.error("keychain_read_failed service=\(service, privacy: .public) status=\(status, privacy: .public)")
            }
            return nil
        }
        guard let attributes = item as? [String: Any],
              let data = attributes[kSecValueData as String] as? Data,
              let value = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        let storedAccessibility = attributes[kSecAttrAccessible as String] as? String
        if storedAccessibility != (accessibility as String) {
            write(value, service: service, account: account)
        }
        return value
    }

    @discardableResult
    static func write(_ value: String, service: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let deleteStatus = SecItemDelete(query as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            keychainLog.error("keychain_replace_delete_failed service=\(service, privacy: .public) status=\(deleteStatus, privacy: .public)")
        }
        var add = query
        add[kSecAttrAccessible as String] = accessibility
        add[kSecValueData as String] = data
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus != errSecSuccess {
            keychainLog.error("keychain_write_failed service=\(service, privacy: .public) status=\(addStatus, privacy: .public)")
            return false
        }
        return true
    }

    @discardableResult
    static func delete(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            keychainLog.error("keychain_delete_failed service=\(service, privacy: .public) status=\(status, privacy: .public)")
            return false
        }
        return true
    }
}
