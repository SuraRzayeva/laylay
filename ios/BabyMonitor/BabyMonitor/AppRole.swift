//
//  AppRole.swift
//  BabyMonitor
//
//  Role chosen once at first launch, persisted. Moves into KeychainIdentity in
//  slice 2 (SPEC: identity survives reinstall; UserDefaults is enough until then).
//

import Foundation

enum AppRole: String {
    case baby
    case parent

    static let storageKey = "app.role"
}
