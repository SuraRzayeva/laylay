//
//  ConnectionMonitor.swift
//  BabyMonitor
//
//  The adapter around the pure machine: samples the transport's readouts and the
//  device's own network path twice a second, feeds them in as signals, publishes
//  the state for views to render. All connection state logic stays in the machine;
//  this file only carries signals to it.
//
//  Runs only while the parent is on Live — Home renders presence, and the token
//  server being unreachable there is an error with a retry button, not a state.
//

import Combine
import Foundation
import Network

@MainActor
final class ConnectionMonitor: ObservableObject {
    @Published private(set) var state: ParentConnectionState = .connecting

    /// Media already back while an outage state waits out its recovery hold —
    /// the view shows live video with a "stabilizing" chip instead of the dark
    /// outage treatment. See the machine for the on-device amendment.
    @Published private(set) var isRecovering = false

    /// The parent's own route, from NWPathMonitor. Zero-second hold by SPEC:
    /// airplane mode on this device is known instantly, not inferred from silence.
    @Published private(set) var hasNetworkPath = true

    /// When received audio last stopped — continuous across relabels; the
    /// Interrupted screen's elapsed time, and the alarm's clock.
    var silenceStartedAt: Date? { machine.silenceStartedAt }

    /// Media has flowed since the machine last began Connecting — the alarm's
    /// "mid-session" gate: SPEC's alarm never fires at session start.
    var hasMediaFlowed: Bool { machine.hasMediaFlowed }

    private var machine = ConnectionStateMachine()
    private var pathMonitor: NWPathMonitor?
    private var sampleTask: Task<Void, Never>?

    /// MIC_ERROR..MIC_RESTORED latch, set from the baby's telemetry by
    /// `ParentSession`. The call-reclaim failure (slice 9) arrives separately,
    /// read straight off the transport in `sample`.
    private var isMicFailed = false

    func begin(transport: TransportService) {
        machine.begin(at: Date())
        state = machine.state
        startPathMonitor()

        sampleTask?.cancel()
        sampleTask = Task { [weak self, weak transport] in
            while !Task.isCancelled {
                guard let self, let transport else { return }
                sample(transport)
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func end() {
        sampleTask?.cancel()
        sampleTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    func setMicFailed(_ failed: Bool) {
        isMicFailed = failed
    }

    private func sample(_ transport: TransportService) {
        let signals = ConnectionSignals(
            quality: transport.linkQuality,
            isRoomConnected: transport.isConnected,
            isSDKReconnecting: transport.isReconnecting,
            isBabyPresent: !transport.remoteIdentities.isEmpty,
            // Tight threshold so silence is noticed fast; the machine itself
            // absorbs the ~1s stats-cadence jitter (short gaps never reset the
            // recovery hold) and backdates the silence clock from audioSilence.
            // DTX keepalives hold this near 0 in a silent nursery.
            isAudioFlowing: (transport.audioSilence ?? .infinity) < 1.0,
            audioSilence: transport.audioSilence,
            hasOwnNetworkPath: hasNetworkPath,
            // Either cause: baby-side telemetry (slice 10) or this device's own
            // playback dead after a call (slice 9) — audio is the product, and
            // both are "the connection looks fine but you can't hear anything".
            isMicFailed: isMicFailed || transport.didReclaimFail
        )

        let next = machine.update(signals, at: Date())
        if next != state {
            transport.log("machine → \(next.shortLabel)")
            state = next
        }
        if machine.isRecovering != isRecovering {
            isRecovering = machine.isRecovering
        }
    }

    /// A fresh monitor per begin: NWPathMonitor cannot be restarted after cancel.
    private func startPathMonitor() {
        pathMonitor?.cancel()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.hasNetworkPath = satisfied
            }
        }
        monitor.start(queue: DispatchQueue(label: "connection.path"))
        pathMonitor = monitor
    }
}
