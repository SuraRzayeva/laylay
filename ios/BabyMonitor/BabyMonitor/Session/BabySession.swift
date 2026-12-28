//
//  BabySession.swift
//  BabyMonitor
//
//  The nursery phone's lifecycle: Standby ↔ Live, and the ledger of who is watching.
//  Every "is anybody there?" question in the baby UI is answered here — views read a
//  phase and a count, never a connection flag.
//

import Combine
import Foundation

@MainActor
final class BabySession: ObservableObject {
    enum Phase: Equatable {
        /// Joined to the room, publishing nothing. Camera cold.
        case standby
        /// Publishing camera + mic.
        case live
    }

    /// SPEC: green publishing / amber reconnecting / red no server.
    enum Status {
        case ok
        case reconnecting
        case noServer
    }

    @Published private(set) var phase: Phase = .standby

    /// How many parents currently have this device's media. Zero in Standby, and
    /// zero in Live during the 120s wind-down after the last one left.
    @Published private(set) var watcherCount = 0

    @Published private(set) var battery: BatteryReading?

    /// Counts down only while nobody is watching. Shown in Live so the wind-down is
    /// visible rather than mysterious.
    @Published private(set) var secondsUntilStandby: Int?

    /// Age of the freshest watcher lease. A number that climbs past 45 without the
    /// watcher being dropped means this clock isn't running; one that keeps resetting
    /// means renewals are still arriving from a parent we think is dead.
    @Published private(set) var secondsSinceWatcherRenewal: Int?

    /// The ladder stopped this device's video to protect audio (SPEC, Audio-only
    /// rung). The Live screen says so — a frozen preview with no explanation
    /// reads as a broken camera.
    @Published private(set) var isVideoPaused = false

    /// The ladder's rung, for the diagnostics footer.
    @Published private(set) var degradationLabel = "—"

    /// Is this device's own camera / mic actually producing? SPEC: capture
    /// failures are announced (CAMERA_ERROR / MIC_ERROR), retried with backoff,
    /// and withdrawn on evidence (CAMERA_RESTORED / MIC_RESTORED). Shown on the
    /// nursery screen too — the phone in the room is the only place the truth
    /// about its own camera exists.
    @Published private(set) var cameraHealth: CaptureHealth = .ok
    @Published private(set) var micHealth: CaptureHealth = .ok

    let transport = TransportService()
    let credentials: SessionCredentials

    /// SPEC / decisions.md: no subscriber for ~2 minutes → unpublish. Measured from
    /// the last START heard from anyone, so it survives the SFU failing to notice a
    /// dead parent. The cushion is deliberate — a parent that is merely reconnecting
    /// gets its video back instantly rather than waiting on a camera restart.
    private static let publishGrace: TimeInterval = 120

    /// How long a watcher stays in the ledger without renewing. Shorter than the
    /// publish grace on purpose: the indicator must stop claiming someone is
    /// watching well before the camera actually goes off. Two missed renewals
    /// plus margin (renewals arrive every 5s — tightened with the renewal
    /// interval on device 2026-08-02).
    private static let watcherLease: TimeInterval = 12

    /// Identities with an open START, each with the time it last renewed. A
    /// *collection*, not a parent: the wire protocol stays indifferent to how many
    /// parents exist, which is the expensive place to discover a one-parent
    /// assumption later (decisions.md, "Not building").
    private var watchers: [String: Date] = [:]

    /// Drives the camera. Separate from the ledger because the two answer different
    /// questions: "is anyone watching" has to go false quickly and honestly, while
    /// "should the camera still be on" is allowed a cushion.
    private var lastWatcherHeardAt: Date?
    private var lastSentBattery: BatteryReading?
    private var lastKnownPresent: Set<String> = []
    private var aloneSince: Date?
    private var lastRevalidate: Date?

    /// See `ParentSession` — a replaced pairing strands whichever device didn't
    /// re-fetch, and the nursery phone is just as likely to be the stale one.
    private static let aloneBeforeSuspectingPairing: TimeInterval = 20
    private static let revalidateInterval: TimeInterval = 30

    /// Called when this device has been connected and alone long enough that a
    /// replaced pairing is the likely explanation. Wired to the coordinator.
    var onPairingSuspect: (() async -> Void)?
    private var tickTask: Task<Void, Never>?

    /// Room-connect retry, same shape as the parent's. The SDK's own reconnect
    /// covers blips; after a long outage it gives up entirely and the room stays
    /// disconnected — and this device is unattended, so nothing may ever require
    /// a tap in the nursery. Found on device: airplane mode long enough for the
    /// SDK to give up left the baby out of the room forever, and the parent
    /// stuck on "Baby device is offline" no matter what came back.
    private var retryIndex = 0
    private var nextRetryAt: Date?

    /// SPEC's ladder, run against this device's *own* uplink — the baby guards
    /// its publish leg; the parent guards its own subscribe leg separately.
    private var degradation = DegradationPolicy()
    private var lastRung: DegradationRung = .healthy

    /// One policy per stream. Pure and tested: the interesting behaviour is a
    /// backoff over a minute or two on a phone in another room, where nobody
    /// is watching it happen.
    private var cameraPolicy = CaptureHealthPolicy()
    private var micPolicy = CaptureHealthPolicy()

    init(credentials: SessionCredentials) {
        self.credentials = credentials
    }

    var status: Status {
        switch transport.connectionState {
        case "connected": .ok
        case "connecting", "reconnecting": .reconnecting
        default: .noServer
        }
    }

    /// SPEC: the indicator means a parent has this device's media — not that one is
    /// in the room. It is the same signal that keeps the camera publishing, so the
    /// two can never disagree.
    var isWatched: Bool {
        watcherCount > 0
    }

    // MARK: - Lifecycle

    func start() async {
        guard tickTask == nil else { return }

        DeviceBattery.startMonitoring()
        battery = DeviceBattery.reading

        transport.onMessage = { [weak self] message, sender in
            self?.handle(message, from: sender)
        }
        transport.startPolling()

        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }

        await transport.connect(url: credentials.url, token: credentials.token, as: .baby)
    }

    /// Tell the parent phone the pairing is gone — same contract as the parent's
    /// side: a hint that saves the peer its alone-timer, never the authority.
    func announceUnpaired() async {
        try? await transport.send(.unpaired)
    }

    func stop() async {
        tickTask?.cancel()
        tickTask = nil
        transport.stopPolling()
        await transport.disconnect()
    }

    // MARK: - Control messages

    private func handle(_ message: ControlMessage, from sender: String) {
        switch message {
        case .start:
            // Renewals land here every 20s, so only a genuinely new watcher gets the
            // battery re-announced — otherwise "on change" becomes "every 20s".
            let isNewWatcher = watchers[sender] == nil
            watchers[sender] = Date()
            lastWatcherHeardAt = Date()
            watcherCount = watchers.count
            // A parent that just arrived has an empty battery readout until this
            // device's charge next moves, which on a plugged-in phone can be never.
            if isNewWatcher { lastSentBattery = nil }
            goLive()

        case .stop:
            // "This parent stopped watching", not "end the session" — so it only
            // stops the camera when it empties the ledger. With a second parent
            // still watching, this is bookkeeping and nothing else happens.
            //
            // No grace when the last watcher says so explicitly: it told us it is
            // gone, restarting costs one button press, and a camera left hot with
            // nobody watching is the thing the unpublish rule exists to prevent.
            // The 120s grace is kept for watchers that *vanish* — see `tick`.
            watchers.removeValue(forKey: sender)
            watcherCount = watchers.count
            if watchers.isEmpty {
                lastWatcherHeardAt = nil
                secondsUntilStandby = nil
                returnToStandby()
            }

        case .switchCamera:
            // Accepted in Standby too: the intent is remembered by the
            // transport and applied when the camera next starts, so a flip that
            // arrives a moment before START isn't silently lost.
            transport.toggleCameraPosition()

        case let .nightMode(on):
            transport.setNightMode(on)

        case .unpaired:
            // The parent phone was unpaired from its own Settings. Verify rather
            // than obey: the server's 403 is what actually sends this device back
            // to its QR screen.
            transport.log("peer says unpaired — re-checking")
            Task { await onPairingSuspect?() }

        case .battery, .videoPaused, .videoResumed,
             .cameraError, .cameraRestored, .micError, .micRestored:
            // Baby → Parent only. Ignored if they ever come back the other way.
            break
        }
    }

    private func goLive() {
        guard phase == .standby else { return }
        phase = .live
        degradation.begin(at: Date())
        lastRung = .healthy
        transport.setPublishing(true)
    }

    private func returnToStandby() {
        guard phase == .live else { return }
        phase = .standby
        lastWatcherHeardAt = nil
        secondsUntilStandby = nil
        transport.setPublishing(false)
        // The pause must not outlive the session it protected: the next START
        // gets a full camera, and the ladder starts over with it.
        transport.setVideoPaused(false)
        // Low-light mode goes with the session for the same reason the parent's
        // toggle resets: the parent has no way to be told what mode this camera
        // is in, so a mode surviving into a session that never asked for it
        // would leave the toggle lying. The camera *position* does survive —
        // that control is a momentary flip with nothing on screen to contradict.
        transport.setNightMode(false)
        isVideoPaused = false
        degradationLabel = "—"
        // A camera that is off on purpose is not a failing camera: the next
        // session judges itself from scratch, start grace and all.
        cameraPolicy.reset()
        micPolicy.reset()
        cameraHealth = .ok
        micHealth = .ok
    }

    // MARK: - Clock

    private func tick() {
        let present = Set(transport.remoteIdentities)
        let now = Date()

        keepRoomAlive(now: now)

        // Two ways to stop being a watcher, and the ledger needs both. Leaving the
        // room is the fast one. Going quiet is the one that matters: a force-quit
        // parent stayed in the participant list indefinitely on device, so presence
        // alone left the nursery claiming it was being watched forever.
        for (identity, lastRenewed) in watchers {
            let age = now.timeIntervalSince(lastRenewed)
            if !present.contains(identity) {
                watchers.removeValue(forKey: identity)
                transport.log("watcher \(identity.prefix(8)) dropped — left the room")
            } else if age > Self.watcherLease {
                watchers.removeValue(forKey: identity)
                transport.log("watcher \(identity.prefix(8)) dropped — lease expired (\(Int(age))s)")
            }
        }
        watcherCount = watchers.count

        // On screen, live, because two rounds of testing couldn't tell "the lease
        // never expired" from "the clock that expires it isn't running".
        secondsSinceWatcherRenewal = watchers.values.max().map { Int(now.timeIntervalSince($0)) }

        // Someone new in the room gets the battery announced rather than having to
        // wait for the charge to move — on a phone that lives on a charger that can
        // be hours, and an empty readout is indistinguishable from a broken one.
        if !present.subtracting(lastKnownPresent).isEmpty {
            lastSentBattery = nil
        }
        lastKnownPresent = present
        checkForReplacedPairing(isAlone: present.isEmpty)

        updateCameraClock(now: now)
        updateDegradation(now: now)
        updateCaptureHealth(now: now)
        readBattery()
    }

    /// SPEC: capture failures send CAMERA_ERROR / MIC_ERROR, retry with backoff,
    /// and send CAMERA_RESTORED / MIC_RESTORED on success. The judgement is the
    /// pure policy's; this only carries signals in, and messages and restarts
    /// out.
    ///
    /// Camera and mic are handled apart rather than in a loop because they are
    /// not the same kind of news: a dead camera is a card on the parent's
    /// screen, a dead mic is the product failing and rings the alarm.
    private func updateCaptureHealth(now: Date) {
        // While iOS holds the audio session — a call, Siri, an alarm on this
        // phone — capture is *supposed* to be stopped, so neither stream is
        // judged and nothing is retried against an interruption that owns the
        // hardware. SPEC: the parent reads this as Interrupted, which it will,
        // from the audio simply stopping. What earns a Mic failed is the case
        // this slice exists for: the call ends and capture never comes back.
        let isInterrupted = transport.isCallInterrupted

        let camera = cameraPolicy.update(CaptureSignals(
            isExpected: transport.isCapturingVideo && !isInterrupted,
            silence: transport.localVideoSilence,
            // A backgrounded app has no camera by iOS policy — retrying there
            // spends the ladder on attempts that cannot work. The parent is
            // still told the picture is gone.
            canRetry: transport.isForeground
        ), at: now)

        if camera.health != cameraHealth {
            cameraHealth = camera.health
            let failed = camera.health == .failed
            transport.log(failed
                ? "camera stopped delivering frames — telling the parent"
                : "camera frames back")
            Task { try? await transport.send(failed ? .cameraError : .cameraRestored) }
        }
        if camera.shouldRetry {
            transport.restartCameraCapture(attempt: camera.attempt)
        }

        let mic = micPolicy.update(CaptureSignals(
            isExpected: transport.isCapturingAudio && !isInterrupted,
            silence: transport.localAudioSilence,
            // The mic keeps working in the background — that is what the audio
            // background mode is for, and it is the half that matters.
            canRetry: true
        ), at: now)

        if mic.health != micHealth {
            micHealth = mic.health
            let failed = mic.health == .failed
            transport.log(failed
                ? "MIC STOPPED DELIVERING AUDIO — telling the parent"
                : "mic audio back")
            Task { try? await transport.send(failed ? .micError : .micRestored) }
        }
        if mic.shouldRetry {
            transport.restartMicCapture(attempt: mic.attempt)
        }
    }

    /// The baby's half of SPEC's ladder: bad uplink 13s → stop video, tell the
    /// parent why; good 10s → video back, no renegotiation, no audio gap. Audio
    /// is never touched from here — no rung is allowed to reach it.
    private func updateDegradation(now: Date) {
        guard phase == .live else { return }

        // A camera that is gone is not a bandwidth problem. While the app is
        // backgrounded (iOS owns the camera) or the camera has plainly failed,
        // the ladder has nothing to protect audio *from*, and running it
        // anyway produced the cycling seen on device 2026-08-02: black screen,
        // "Reduced video quality", "Video paused to protect audio", repeat,
        // with the real reason — the camera stopped — never said. The rungs
        // are restarted rather than frozen: quality evidence from before the
        // camera died says nothing about the link that comes back.
        guard transport.isForeground, cameraHealth == .ok else {
            if lastRung != .healthy || degradationLabel != "—" {
                transport.log("ladder stood down — the camera, not the link, is the problem")
                degradation.begin(at: now)
                lastRung = .healthy
                degradationLabel = "—"
            }
            if isVideoPaused {
                isVideoPaused = false
                transport.setVideoPaused(false)
                Task { try? await transport.send(.videoResumed) }
            }
            return
        }

        let rung = degradation.update(DegradationSignals(
            quality: transport.ownLinkQuality,
            // The baby publishes rather than receives, so "flowing" for its leg
            // is the room link being up and not inside a reconnect.
            isFlowing: transport.isConnected && !transport.isReconnecting
        ), at: now)

        if degradationLabel != rung.label { degradationLabel = rung.label }
        guard rung != lastRung else { return }
        lastRung = rung

        if rung == .audioOnly, !isVideoPaused {
            isVideoPaused = true
            transport.log("uplink poor 13s — pausing video to protect audio")
            transport.setVideoPaused(true)
            // Telemetry may die on the same bad uplink it reports; the parent's
            // own state machine still shows Critical off the SFU's quality score.
            Task { try? await transport.send(.videoPaused) }
        } else if rung == .healthy, isVideoPaused {
            isVideoPaused = false
            transport.log("uplink recovered — resuming video")
            transport.setVideoPaused(false)
            Task { try? await transport.send(.videoResumed) }
        }
    }

    /// Reconnect immediately at first notice, then on SPEC's backoff (5/10/20s,
    /// capped 30). `transport.connect` no-ops unless the room is genuinely
    /// disconnected, so this never fights the SDK's own reconnect.
    private func keepRoomAlive(now: Date) {
        guard transport.isDisconnected else {
            retryIndex = 0
            nextRetryAt = nil
            return
        }
        if let at = nextRetryAt, now < at { return }

        let backoff = ConnectionStateMachine.Holds.retryBackoff
        let delay = backoff[min(retryIndex, backoff.count - 1)]
        retryIndex += 1
        nextRetryAt = now.addingTimeInterval(delay)
        transport.log("room retry \(retryIndex) — next in \(Int(delay))s")
        Task { await transport.connect(url: credentials.url, token: credentials.token, as: .baby) }
    }

    /// The camera runs on the last START heard from *anyone*, not on the ledger:
    /// the ledger is deliberately quick to forget, and a parent that drops for
    /// twenty seconds and comes back should find its video still there rather than
    /// waiting on a camera restart.
    private func updateCameraClock(now: Date) {
        guard phase == .live, let last = lastWatcherHeardAt else {
            secondsUntilStandby = nil
            return
        }

        let remaining = Self.publishGrace - now.timeIntervalSince(last)
        guard remaining > 0 else {
            returnToStandby()
            return
        }
        // Only counts down once nobody is claiming to watch — while a parent is
        // renewing, there is nothing to count down to.
        secondsUntilStandby = watchers.isEmpty ? max(0, Int(remaining.rounded(.up))) : nil
    }

    /// Connected but alone for far too long: the pairing may have been replaced
    /// while this device was running, leaving it holding a token for a room the
    /// parent will never join. Asking the server costs one request per 30s.
    private func checkForReplacedPairing(isAlone: Bool) {
        guard transport.isConnected, isAlone else {
            aloneSince = nil
            return
        }
        if aloneSince == nil { aloneSince = Date() }

        guard let since = aloneSince,
              Date().timeIntervalSince(since) >= Self.aloneBeforeSuspectingPairing,
              Date().timeIntervalSince(lastRevalidate ?? .distantPast) >= Self.revalidateInterval
        else { return }

        lastRevalidate = Date()
        Task { await onPairingSuspect?() }
    }

    /// SPEC: BATTERY goes over the wire on change. It is also sent once when a parent
    /// starts watching — otherwise Home shows a blank until the charge next moves,
    /// which on a phone that lives on a charger is indistinguishable from broken.
    private func readBattery() {
        guard let reading = DeviceBattery.reading else { return }
        battery = reading

        guard reading != lastSentBattery, !transport.remoteIdentities.isEmpty else { return }
        lastSentBattery = reading
        Task { try? await transport.send(.battery(percent: reading.percent, isCharging: reading.isCharging)) }
    }
}
