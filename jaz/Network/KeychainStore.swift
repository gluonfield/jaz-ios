import Foundation
import os
import Security

private let keychainLog = Logger(subsystem: "jaz.ios", category: "Keychain")

enum KeychainStore {
    enum ReadResult: Equatable, Sendable {
        case found(String)
        case notFound
        case unavailable(OSStatus)

        var value: String? {
            if case let .found(value) = self {
                return value
            }
            return nil
        }
    }

    static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    static func read(service: String, account: String) -> String? {
        readResult(service: service, account: account).value
    }

    static func readResult(service: String, account: String) -> ReadResult {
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
            if status == errSecItemNotFound {
                return .notFound
            }
            keychainLog.error("keychain_read_failed service=\(service, privacy: .public) status=\(status, privacy: .public)")
            return .unavailable(status)
        }
        guard let attributes = item as? [String: Any],
              let data = attributes[kSecValueData as String] as? Data,
              let value = String(data: data, encoding: .utf8)
        else {
            return .notFound
        }
        let storedAccessibility = attributes[kSecAttrAccessible as String] as? String
        if storedAccessibility != (accessibility as String) {
            write(value, service: service, account: account)
        }
        return .found(value)
    }

    @discardableResult
    static func write(_ value: String, service: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let updates: [String: Any] = [
            kSecAttrAccessible as String: accessibility,
            kSecValueData as String: data,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            keychainLog.error("keychain_update_failed service=\(service, privacy: .public) status=\(updateStatus, privacy: .public)")
            let deleteStatus = SecItemDelete(query as CFDictionary)
            if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
                keychainLog.error("keychain_replace_delete_failed service=\(service, privacy: .public) status=\(deleteStatus, privacy: .public)")
            }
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
