//
//  DiagnosticsFooter.swift
//  BabyMonitor
//
//  What replaced the slice-1 dev panel: the proof line (which server, which room)
//  plus the escape hatches, folded away behind a disclosure so the real screens stay
//  the real screens. Slice 4 gives the parent a proper diagnostics line of its own.
//  Imports SwiftUI only, never LiveKit.
//

import SwiftUI

/// A readout the session layer wants shown that the transport knows nothing about.
struct DiagnosticsRow: Identifiable {
    var id: String { label }
    let label: String
    let value: String
    /// Long values go on their own line under the label. A row that shares one
    /// line with its label is silently truncated when it gets long — which cost
    /// a test round on 2026-08-02, because the truncated half was the evidence.
    var wraps = false
}

struct DiagnosticsFooter: View {
    @ObservedObject var transport: TransportService

    let credentials: SessionCredentials
    let deviceID: String
    var extraRows: [DiagnosticsRow] = []
    var onRecheckPairing: () async -> Void
    /// Baby role only — the way back to the pairing code from the nursery phone.
    var onShowPairingCode: (() -> Void)?
    /// Parent dev builds only: point the transport at a dead LiveKit URL so
    /// Service unreachable can be seen with the token server still up. Lives
    /// only here, behind the diagnostics toggle — never in Settings, where a
    /// scrolling parent could sever the transport by accident.
    var isLiveKitBroken = false
    var onToggleDeadLiveKit: (() -> Void)?

    /// How the collapsed row presents itself.
    ///
    /// Slice 11a: on the night screen this had to get out of the way, but it is also
    /// the demo's cross-network proof and the thing you read when something is wrong —
    /// so it is folded down, never removed. Beautiful at rest, ugly on demand.
    enum Style {
        /// Home and Standby: the readable proof line stays out. Both phones showing the
        /// same room fetched from the same server is a claim you can film.
        case line
        /// Live: three faint dots. Everything is one tap away and nothing is lost.
        case minimal
    }

    var style: Style = .line

    /// Off by default (Settings → Diagnostics). Observed rather than read once, so the
    /// toggle takes effect without leaving the screen.
    @ObservedObject private var settings = SettingsStore.shared

    @State private var isExpanded = false

    /// Live wants the minimal form; the footer is built once by the root view and
    /// handed down, so this is how the use site asks for it.
    func minimal() -> DiagnosticsFooter {
        var copy = self
        copy.style = .minimal
        return copy
    }

    var body: some View {
        if settings.showsDiagnostics {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    isExpanded.toggle()
                } label: {
                    collapsedRow
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Diagnostics")
                .accessibilityHint(isExpanded
                    ? "Hides connection details"
                    : "Shows connection details")

                if isExpanded {
                    details
                }
            }
        }
    }

    @ViewBuilder private var collapsedRow: some View {
        switch style {
        case .line:
            HStack(spacing: 6) {
                // Server + SDK connection state: SPEC's diagnostics line, and
                // the cross-network proof for the demo.
                Text("\(ServerConfig.host) · room \(credentials.room.prefix(8)) · \(transport.connectionState)")
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                Spacer()
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)

        case .minimal:
            HStack(spacing: 5) {
                Spacer()
                if isExpanded {
                    Text("\(ServerConfig.host) · room \(credentials.room.prefix(8)) · \(transport.connectionState)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(0 ..< 3, id: \.self) { _ in
                        Circle()
                            .fill(Night.onVideoDim.opacity(0.55))
                            .frame(width: 3, height: 3)
                    }
                }
                Spacer()
            }
            // A 3pt dot is not a tap target; the row is.
            .frame(height: 26)
            .contentShape(Rectangle())
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                row("state", transport.connectionState)
                row("room", String(credentials.room.prefix(8)))
                // Device ids, not room ids — truncated and labelled as peers so the
                // two can't be mistaken for each other at a glance. They differ
                // between the phones by design: each shows the *other* device.
                row("peers", transport.remoteIdentities.isEmpty
                    ? "—"
                    : transport.remoteIdentities.map { String($0.prefix(8)) }.joined(separator: ", "))
                row("publishing", transport.isPublishing ? "yes" : "no")
                row("subscribed", transport.isSubscribed ? "yes" : "no")
                row("quality", transport.linkQuality.label,
                    highlight: transport.linkQuality.isPoorOrWorse)
                // The ladder acts on this leg alone; the row above blends both.
                row("own leg", transport.ownLinkQuality.label,
                    highlight: transport.ownLinkQuality.isPoorOrWorse)
                row("audio", "\(transport.audioBytes) B  (\(transport.audioBytesPerSecond)/s)")
                // Resolution is how a lowered simulcast layer is *seen*: it
                // drops below 640×480 while the publish side changes nothing.
                row("video", "\(transport.videoBytes) B  \(String(format: "%.1f", transport.videoFPS)) fps  \(transport.videoResolution)")
                row("since audio", transport.secondsSinceAudio.map { "\($0)s" } ?? "—",
                    highlight: (transport.secondsSinceAudio ?? 0) >= 3)
                row("audio engine", transport.isAudioEngineRunning ? "running" : "stopped",
                    highlight: !transport.isAudioEngineRunning)
                // Read rather than observed: this refreshes at the poll's 2Hz, which
                // is enough to tell "flat because the room is quiet" from "flat
                // because nothing is metering".
                row("audio level", String(format: "%.2f", transport.levels.value))
                row("audio out", transport.audioRoute)
                row("audio category", transport.audioCategory)
                // Slice 9: the interruption/reclaim lifecycle, visible after
                // unlocking — the interesting part happens during the call.
                row("call", transport.isCallInterrupted
                    ? "interrupted"
                    : transport.didReclaimFail ? "reclaim failed" : "—",
                    highlight: transport.isCallInterrupted || transport.didReclaimFail)
                row("level meter", transport.isReceivingAudioLevel ? "live" : "silent")
                row("SFU subscribe", transport.didConfirmSubscriber ? "confirmed" : "—")

                ForEach(extraRows) { extra in
                    if extra.wraps {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(extra.label).foregroundStyle(.secondary)
                            Text(extra.value)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        row(extra.label, extra.value)
                    }
                }

                // Full, and selectable: it's the id the token server knows this phone
                // by, which is what you need in hand to poke the API from a terminal.
                HStack {
                    Text("device").foregroundStyle(.secondary)
                    Spacer()
                    Text(deviceID).lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .textSelection(.enabled)

            HStack(spacing: 16) {
                // No "Switch role" here any more: a role change now unpairs
                // first, and that flow (confirmation included) belongs to
                // Settings. A raw local switch would leave the pairing alive —
                // the exact incoherence the Settings flow exists to prevent.
                Button("Re-check pairing") { Task { await onRecheckPairing() } }
                if let onShowPairingCode {
                    Button("Pairing code", action: onShowPairingCode)
                }
                if let onToggleDeadLiveKit {
                    Button(isLiveKitBroken ? "Fix LiveKit (dev)" : "Break LiveKit (dev)",
                           action: onToggleDeadLiveKit)
                        .foregroundStyle(isLiveKitBroken ? .red : .secondary)
                }
            }
            .font(.caption)

            VStack(alignment: .leading, spacing: 2) {
                Text("log — newest first")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                ForEach(Array(transport.events.prefix(26).enumerated()), id: \.offset) { _, event in
                    Text(event)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ label: String, _ value: String, highlight: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).foregroundStyle(highlight ? .orange : .primary)
        }
    }
}
