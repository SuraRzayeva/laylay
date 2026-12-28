//
//  ParentSessionView.swift
//  BabyMonitor
//
//  Owns the parent phone's session and shows Home or Live. The room connection lives
//  here, so Start monitoring is a subscribe rather than a connect and Stop doesn't
//  cost a reconnect on the way back.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI

struct ParentSessionView: View {
    @StateObject private var session: ParentSession

    let deviceID: String
    var onRecheckPairing: () async -> Void
    var onRevalidatePairing: () async -> Void
    var onUnpairDevice: () async -> String?
    var onSwitchRole: () -> Void

    init(credentials: SessionCredentials,
         deviceID: String,
         onRecheckPairing: @escaping () async -> Void,
         onRevalidatePairing: @escaping () async -> Void,
         onUnpairDevice: @escaping () async -> String?,
         onSwitchRole: @escaping () -> Void)
    {
        _session = StateObject(wrappedValue: ParentSession(credentials: credentials))
        self.deviceID = deviceID
        self.onRecheckPairing = onRecheckPairing
        self.onRevalidatePairing = onRevalidatePairing
        self.onUnpairDevice = onUnpairDevice
        self.onSwitchRole = onSwitchRole
    }

    var body: some View {
        Group {
            switch session.phase {
            case .home:
                ParentHomeView(
                    session: session,
                    transport: session.transport,
                    footer: footer,
                    onUnpair: unpair,
                    maintenance: maintenance
                )
            case .live:
                ParentLiveView(
                    session: session,
                    transport: session.transport,
                    connection: session.connection,
                    alarm: session.alarm,
                    footer: footer
                )
            }
        }
        .task {
            session.onPairingSuspect = onRevalidatePairing
            await session.start()
        }
    }

    /// SPEC: the initiating device disconnects and refreshes immediately. The
    /// server call goes first on purpose — an unpair that fails has to leave the
    /// session running rather than drop a monitoring parent into an empty state.
    private func unpair() async -> String? {
        if let failure = await onUnpairDevice() { return failure }
        // Only after the row is actually gone: told any earlier, the nursery
        // phone could re-ask and still be handed a valid token.
        await session.announceUnpaired()
        await session.stop()
        await onRecheckPairing()
        return nil
    }

    /// Reachable from Settings, because the footer that used to hold these is now off
    /// by default. "Switch role" in particular has no other home in the app.
    private var maintenance: MaintenanceActions {
        MaintenanceActions(
            onRecheckPairing: onRecheckPairing,
            onSwitchRole: onSwitchRole
        )
    }

    private var footer: DiagnosticsFooter {
        DiagnosticsFooter(
            transport: session.transport,
            credentials: session.credentials,
            deviceID: deviceID,
            extraRows: [
                DiagnosticsRow(label: "machine", value: session.machineLabel),
                DiagnosticsRow(label: "alarm", value: session.alarmLabel),
                DiagnosticsRow(label: "ladder", value: session.degradationLabel),
                DiagnosticsRow(label: "mic", value: MicPermission.label),
                // What the nursery phone last said about its own hardware. The
                // machine row above says what the *connection* looks like, and
                // slice 10 exists because those two can disagree.
                DiagnosticsRow(label: "baby camera",
                               value: session.isCameraFailedOnBaby ? "failed" : "ok"),
                DiagnosticsRow(
                    label: "screen hold",
                    // What we want, then what iOS reports. They must agree.
                    value: "want \(session.keepsScreenAwake ? "on" : "off")"
                        + " · iOS \(session.isIdleTimerDisabledByOS ? "held" : "free")"
                ),
            ],
            onRecheckPairing: onRecheckPairing,
            isLiveKitBroken: session.isLiveKitBroken,
            onToggleDeadLiveKit: { session.setLiveKitBroken(!session.isLiveKitBroken) }
        )
    }
}
