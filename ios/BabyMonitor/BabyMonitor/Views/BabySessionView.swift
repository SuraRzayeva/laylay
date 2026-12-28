//
//  BabySessionView.swift
//  BabyMonitor
//
//  Owns the nursery phone's session and shows whichever of its two screens the
//  session says it is on. The room connection lives here, not on the screens, so
//  Standby ↔ Live never costs a reconnect.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI

struct BabySessionView: View {
    @StateObject private var session: BabySession

    let deviceID: String
    var onRecheckPairing: () async -> Void
    var onRevalidatePairing: () async -> Void
    var onUnpairDevice: () async -> String?
    var onShowPairingCode: () -> Void
    var onCheckCameraAndMic: () -> Void
    var onSwitchRole: () -> Void

    init(credentials: SessionCredentials,
         deviceID: String,
         onRecheckPairing: @escaping () async -> Void,
         onRevalidatePairing: @escaping () async -> Void,
         onUnpairDevice: @escaping () async -> String?,
         onShowPairingCode: @escaping () -> Void,
         onCheckCameraAndMic: @escaping () -> Void,
         onSwitchRole: @escaping () -> Void)
    {
        _session = StateObject(wrappedValue: BabySession(credentials: credentials))
        self.deviceID = deviceID
        self.onRecheckPairing = onRecheckPairing
        self.onRevalidatePairing = onRevalidatePairing
        self.onUnpairDevice = onUnpairDevice
        self.onShowPairingCode = onShowPairingCode
        self.onCheckCameraAndMic = onCheckCameraAndMic
        self.onSwitchRole = onSwitchRole
    }

    var body: some View {
        Group {
            switch session.phase {
            case .standby:
                BabyStandbyView(
                    session: session,
                    transport: session.transport,
                    footer: footer,
                    onUnpair: unpair,
                    onCheckCameraAndMic: onCheckCameraAndMic,
                    maintenance: maintenance
                )
            case .live:
                BabyLiveView(session: session, transport: session.transport, footer: footer)
            }
        }
        .task {
            session.onPairingSuspect = onRevalidatePairing
            await session.start()
        }
    }

    /// Same order as the parent's: server first, so a failed unpair leaves the
    /// nursery phone exactly as it was rather than stranded on its QR screen.
    private func unpair() async -> String? {
        if let failure = await onUnpairDevice() { return failure }
        // Only after the row is actually gone — same ordering as the parent's.
        await session.announceUnpaired()
        await session.stop()
        await onRecheckPairing()
        return nil
    }

    /// Reachable from Settings now that the footer is off by default. The pairing code
    /// matters most here: it is how you re-pair *from the nursery phone*, and there is
    /// no other route to it that doesn't go through unpairing first.
    private var maintenance: MaintenanceActions {
        MaintenanceActions(
            onRecheckPairing: onRecheckPairing,
            onSwitchRole: onSwitchRole,
            onShowPairingCode: onShowPairingCode
        )
    }

    private var footer: DiagnosticsFooter {
        DiagnosticsFooter(
            transport: session.transport,
            credentials: session.credentials,
            deviceID: deviceID,
            extraRows: [
                DiagnosticsRow(label: "ladder", value: session.degradationLabel),
                DiagnosticsRow(label: "mic", value: MicPermission.label),
                // Baby-only: whether iOS is holding this phone in the app. Here
                // rather than in the shared footer because it is meaningless on
                // the parent, which is supposed to be locked and pocketed.
                DiagnosticsRow(label: "guided", value: GuidedAccess.label),
                // The watcher lease. It used to be printed on the Live screen itself,
                // which put a number that only means something to its author in a room
                // with a sleeping baby in it. Still here, where numbers belong.
                DiagnosticsRow(
                    label: "watcher lease",
                    value: session.secondsSinceWatcherRenewal.map { "renewed \($0)s ago" }
                        ?? (session.isWatched ? "held" : "—")
                ),
                // Capture health beside its evidence: the two silence clocks
                // are what the policy actually judges, and a failure that
                // nobody can trace back to a number costs a whole test round.
                DiagnosticsRow(
                    label: "capture",
                    value: "cam \(session.cameraHealth.label) · mic \(session.micHealth.label)"
                ),
                DiagnosticsRow(
                    label: "since frame/pcm",
                    value: "\(Self.seconds(session.transport.localVideoSilence))"
                        + " · \(Self.seconds(session.transport.localAudioSilence))"
                ),
                // What is leaving this phone, against what the parent says
                // arrives: the only way to tell a publisher holding its top
                // layer back from an SFU declining to forward it.
                DiagnosticsRow(label: "sending", value: session.transport.localVideoLayers,
                               wraps: true),
                DiagnosticsRow(label: "encoder limit", value: session.transport.localVideoLimit),
            ],
            onRecheckPairing: onRecheckPairing,
            onShowPairingCode: onShowPairingCode
        )
    }

    /// `—` while capture is off, so an empty clock can't be read as a stall.
    private static func seconds(_ interval: TimeInterval?) -> String {
        interval.map { "\(Int($0))s" } ?? "—"
    }
}

/// The dot in the corner of both baby screens. SPEC: green publishing / amber
/// reconnecting / red no server — the state is decided in `BabySession`, this only
/// paints it.
struct BabyStatusDot: View {
    let status: BabySession.Status
    let isPublishing: Bool

    var body: some View {
        HStack(spacing: Space.sm) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.8), radius: 5)
            Text(label)
                .font(NightType.meta)
                .foregroundStyle(Night.inkDim)
        }
    }

    private var color: Color {
        switch status {
        case .ok: Night.mint
        case .reconnecting: Night.peach
        case .noServer: Night.rose
        }
    }

    private var label: String {
        switch status {
        case .ok: isPublishing ? "Publishing" : "Connected"
        case .reconnecting: "Reconnecting"
        case .noServer: "No server"
        }
    }
}
