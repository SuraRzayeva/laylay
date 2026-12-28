//
//  KeychainIdentity.swift
//  BabyMonitor
//
//  Device identity — a UUID and a role — in the Keychain, not UserDefaults, so it
//  survives delete-and-reinstall. Pairing that outlives a reinstall is a real
//  quality difference (decisions.md); the pairing record lives on the server and
//  is looked up by this UUID, so keeping the UUID keeps the pairing.
//
//  The UUID is also the bearer credential for token requests — named as a
//  conscious simplification in decisions.md. It never appears in the QR.
//

import Foundation
import Security

enum KeychainIdentity {
    private static let service = "com.vaipo.babymonitor.identity"
    private static let deviceIDAccount = "device_id"
    private static let roleAccount = "role"

    /// Reads the device UUID, minting and storing one on first ever launch.
    static func deviceID() -> String {
        if let existing = read(deviceIDAccount) { return existing }
        let fresh = UUID().uuidString
        write(fresh, account: deviceIDAccount)
        return fresh
    }

    static var role: AppRole? {
        get { read(roleAccount).flatMap(AppRole.init(rawValue:)) }
        set {
            if let newValue {
                write(newValue.rawValue, account: roleAccount)
            } else {
                delete(roleAccount)
            }
        }
    }

    // MARK: - Keychain primitives

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(_ account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8)
        else { return nil }

        return value
    }

    private static func write(_ value: String, account: String) {
        delete(account)

        var attributes = query(account)
        attributes[kSecValueData as String] = Data(value.utf8)
        // The baby device is expected to reboot unattended and come back without
        // anyone typing a passcode in the nursery — but identity should not follow
        // a backup onto a different phone, so: after first unlock, this device only.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
