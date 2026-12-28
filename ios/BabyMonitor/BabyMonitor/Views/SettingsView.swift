//
//  SettingsView.swift
//  BabyMonitor
//
//  SPEC "Settings": appearance (both roles), siren escalation (parent only),
//  unpair this device (both roles, always behind a confirmation).
//
//  Reached from Home and Standby only — never from a Live screen. Unpair is the
//  one control in this app that can silently end monitoring, which is the exact
//  failure mode the product exists to prevent, so it is never a single tap and
//  never sits somewhere a hand lands at 3am.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI

/// The escape hatches that used to live inside the diagnostics footer.
///
/// Slice 11a hid that footer behind a flag, and these are not diagnostics — they are the
/// only way to get back to the pairing code from the nursery phone, and the paired
/// device's only route to changing its role. Losing them with the readouts would have
/// been a silent feature deletion, so they moved here instead.
struct MaintenanceActions {
    var onRecheckPairing: () async -> Void
    /// The local half of a role change: clears the stored role, which sends this
    /// phone back to the role picker. On a paired device the unpair goes first —
    /// `SettingsView` owns that ordering.
    var onSwitchRole: () -> Void
    /// Baby role only.
    var onShowPairingCode: (() -> Void)?
}

struct SettingsView: View {
    let role: AppRole
    /// Returns a message if the unpair failed, `nil` if it went through. On
    /// success the caller has already disconnected this device and moved the app
    /// to its unpaired screen — this sheet's presenter is gone with it.
    var onUnpair: () async -> String?
    var maintenance: MaintenanceActions?

    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var isConfirmingUnpair = false
    @State private var isUnpairing = false
    @State private var unpairError: String?

    @State private var isConfirmingRoleChange = false
    @State private var isChangingRole = false
    @State private var roleChangeError: String?

    var body: some View {
        NavigationStack {
            Form {
                if role == .parent { alarmSection }
                pairingSection
                deviceSection
                diagnosticsSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // An alert rather than a confirmation dialog, and on the Form rather
            // than the Section: a dialog can be dismissed by tapping the
            // background, which makes "not now" and "didn't mean to touch that"
            // the same gesture. SPEC wants this one behind a real choice, so the
            // only ways out are Cancel and Unpair.
            .alert("Unpair this device?", isPresented: $isConfirmingUnpair) {
                Button("Cancel", role: .cancel) {}
                Button("Unpair", role: .destructive, action: unpair)
            } message: {
                Text("Monitoring stops on both phones. You'll need to scan the code "
                    + "again to pair them.")
            }
            // A role change on a paired device is an unpair with a different
            // destination — a pairing is "this phone is the baby, that one the
            // parent", and a role change falsifies it. Leaving the record alive
            // is how two phones both end up claiming to be the baby.
            .alert("Change this device's role?", isPresented: $isConfirmingRoleChange) {
                Button("Cancel", role: .cancel) {}
                Button("Unpair and change role", role: .destructive, action: changeRole)
            } message: {
                Text("This unpairs both phones and monitoring stops. This phone then "
                    + "starts over from choosing a role.")
            }
        }
        // A sheet is its own presentation: without this it can come up in the
        // system's appearance while the app behind it is forced dark.
        .preferredColorScheme(.dark)
    }

    // MARK: - Sections

    private var alarmSection: some View {
        Section {
            Toggle("Escalate to siren", isOn: $settings.escalatesToSiren)
        } header: {
            Text("Alarm")
        } footer: {
            Text("On: the alarm chimes, then sounds a siren after a minute. Off: it keeps "
                + "chiming every minute instead. The chime itself can't be turned off.")
        }
    }

    private var pairingSection: some View {
        Section {
            Button(role: .destructive) {
                isConfirmingUnpair = true
            } label: {
                HStack {
                    Text("Unpair this device")
                    if isUnpairing {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isUnpairing)

            if let unpairError {
                Text(unpairError)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Pairing")
        } footer: {
            Text(unpairExplanation)
        }
    }

    /// SPEC (slice 11a): the diagnostics readouts are developer furniture on a screen a
    /// parent looks at in the dark, so they are off by default — but they are also the
    /// evidence trail that found three defects in slice 10 and the cross-network proof
    /// the demo points a camera at. A flag, never a deletion.
    /// Grouped by what a person is trying to do, not by where the buttons used to live.
    /// Changing a device's role is a *device* question, so it sits with pairing — filing
    /// it under "Diagnostics" because that is where the old footer put it would have made
    /// the role screen's "you can change this later in Settings" a lie in practice.
    private var deviceSection: some View {
        Section {
            if let maintenance {
                if let showPairingCode = maintenance.onShowPairingCode {
                    Button("Show pairing code") {
                        // Dismiss first: both of these replace the screen presenting
                        // this sheet, and a view that disappears mid-presentation takes
                        // the presentation context with it.
                        dismiss()
                        showPairingCode()
                    }
                }

                Button("Re-check pairing") {
                    Task { await maintenance.onRecheckPairing() }
                }

                Button("Change this device's role") {
                    isConfirmingRoleChange = true
                }
                .disabled(isChangingRole || isUnpairing)

                if isChangingRole {
                    HStack {
                        Text("Unpairing…")
                            .foregroundStyle(.secondary)
                        Spacer()
                        ProgressView()
                    }
                }

                if let roleChangeError {
                    Text(roleChangeError)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("This device")
        } footer: {
            Text("Changing the role unpairs both phones first, then this phone starts "
                + "again from choosing a role.")
        }
    }

    // "Break LiveKit (dev)" deliberately does not appear here — it lives only in
    // the diagnostics footer, behind the toggle below. Settings is a screen a
    // parent scrolls; a button that severs the transport does not belong one
    // accidental tap away from the siren toggle.
    private var diagnosticsSection: some View {
        Section {
            Toggle("Show diagnostics", isOn: $settings.showsDiagnostics)
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Shows the connection readouts and event log at the bottom of the main "
                + "screens. Off by default — turn it on when something needs explaining.")
        }
    }

    private var unpairExplanation: String {
        switch role {
        case .parent:
            "Deletes the pairing on the server. This phone goes back to “Pair with baby "
                + "device”; the nursery phone shows its code again the next time it asks."
        case .baby:
            "Deletes the pairing on the server. This phone shows its pairing code again; the "
                + "parent phone goes back to “Pair with baby device” the next time it asks."
        }
    }

    // MARK: - Unpair

    private func unpair() {
        isUnpairing = true
        unpairError = nil

        // Unstructured on purpose: a successful unpair tears down the screen
        // presenting this sheet, and the work has to outlive it.
        Task {
            let failure = await onUnpair()
            isUnpairing = false
            unpairError = failure
            if failure == nil { dismiss() }
        }
    }

    // MARK: - Role change

    /// Server first, same as unpair: a role change that can't delete the pairing
    /// doesn't happen, because it would leave the other phone paired to a device
    /// that no longer answers to its role.
    private func changeRole() {
        guard let maintenance else { return }
        isChangingRole = true
        roleChangeError = nil

        Task {
            if let failure = await onUnpair() {
                isChangingRole = false
                roleChangeError = failure
                return
            }
            isChangingRole = false
            dismiss()
            maintenance.onSwitchRole()
        }
    }
}

/// The gear on Home and Standby — the two resting screens. Deliberately absent
/// from both Live screens: Settings is where unpair lives.
struct SettingsButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "gearshape")
                .font(.title3)
                .foregroundStyle(.secondary)
                .padding(8)
        }
        .accessibilityLabel("Settings")
    }
}
