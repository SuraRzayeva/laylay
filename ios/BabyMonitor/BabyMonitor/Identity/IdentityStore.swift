//
//  IdentityStore.swift
//  BabyMonitor
//
//  The observable face of KeychainIdentity — the Keychain can't publish changes,
//  so this holds the role for the view tree.
//

import Combine
import Foundation

@MainActor
final class IdentityStore: ObservableObject {
    /// Stable for the life of the install *and* across reinstalls.
    let deviceID: String

    @Published private(set) var role: AppRole?

    init() {
        deviceID = KeychainIdentity.deviceID()
        role = KeychainIdentity.role ?? Self.roleMigratedFromUserDefaults()
    }

    func choose(_ role: AppRole) {
        KeychainIdentity.role = role
        self.role = role
    }

    /// The local half of a role change: back to the role picker. On a paired
    /// device the unpair must land first — Settings owns that ordering; the
    /// unpaired screens call this directly because they have nothing to strand.
    func clearRole() {
        KeychainIdentity.role = nil
        role = nil
    }

    /// Slice 1 kept the role in `@AppStorage`. Move it across once so the two test
    /// devices don't have to re-pick a role they already picked.
    private static func roleMigratedFromUserDefaults() -> AppRole? {
        let defaults = UserDefaults.standard
        guard let stored = defaults.string(forKey: AppRole.storageKey),
              let role = AppRole(rawValue: stored)
        else { return nil }

        KeychainIdentity.role = role
        defaults.removeObject(forKey: AppRole.storageKey)
        return role
    }
}
