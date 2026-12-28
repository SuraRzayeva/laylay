//
//  SettingsStore.swift
//  BabyMonitor
//
//  Per-device preferences in UserDefaults — preferences, not identity (SPEC
//  "Settings"). Losing them to a reinstall is harmless because every default is
//  the safe value: the siren on, the diagnostics off.
//
//  Shared rather than injected: both settings are device-wide and are read from very
//  different places — the siren by the alarm's half-second tick, the diagnostics flag
//  by a footer on five screens. One store, one set of keys.
//
//  There is no appearance setting. The app is dark, everywhere, with no way to change
//  it — see decisions.md, "Dark only".
//

import Combine
import SwiftUI

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    /// The same key `AlarmController` reads on every tick. It re-reads rather
    /// than observing, so flipping this mid-outage takes effect within half a
    /// second — including switching a running siren back to the chime.
    @Published var escalatesToSiren: Bool {
        didSet { defaults.set(escalatesToSiren, forKey: AlarmController.escalateToSirenKey) }
    }

    /// Slice 11a: the diagnostics footer, off by default.
    ///
    /// It earned its place across ten slices — it is the on-device evidence trail and
    /// the cross-network proof you can point a camera at — but it is developer furniture
    /// on a screen a parent looks at in the dark. A flag rather than a deletion, because
    /// the first real bug will want it back, and so will the demo.
    @Published var showsDiagnostics: Bool {
        didSet { defaults.set(showsDiagnostics, forKey: Self.diagnosticsKey) }
    }

    static let diagnosticsKey = "settings.showsDiagnostics"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Unset means the default, and the default is the safe value. Written
        // in `init` so the `didSet` writes above can't fire on a value that was
        // only ever read.
        escalatesToSiren = defaults.object(forKey: AlarmController.escalateToSirenKey) == nil
            ? true
            : defaults.bool(forKey: AlarmController.escalateToSirenKey)
        showsDiagnostics = defaults.bool(forKey: Self.diagnosticsKey)
    }
}
