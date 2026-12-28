//
//  ServerConfig.swift
//  BabyMonitor
//
//  Where the token server lives. One line to change, in one place.
//

import Foundation

enum ServerConfig {
    /// ⚠️ Set this to the deployed token server before running on devices.
    ///
    /// It must be the *deployed* URL, not localhost: the two phones can't reach
    /// your Mac. Railway gives you `https://<something>.up.railway.app`; the README's
    /// "Pointing the app at your local server" covers the tunnel and LAN alternatives.
    static let baseURLString = "https://REPLACE-ME.example"

    /// Trailing slashes and stray whitespace are stripped here rather than trusted:
    /// pasting `https://…app/` would otherwise build `…app//register` and 404
    /// every call for a reason nobody would guess at from the phone.
    static var normalizedBase: String {
        var value = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    static var baseURL: URL {
        URL(string: normalizedBase) ?? URL(string: "https://invalid.invalid")!
    }

    /// So the first run explains itself instead of failing as a vague network error.
    static var isConfigured: Bool {
        !baseURLString.contains("REPLACE-ME")
    }

    /// Shown in the diagnostics line — proof on camera of which server is in play.
    static var host: String {
        baseURL.host ?? baseURLString
    }
}
