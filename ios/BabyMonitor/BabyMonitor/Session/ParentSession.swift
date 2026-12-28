//
//  ParentSession.swift
//  BabyMonitor
//
//  The parent phone's lifecycle: Home ↔ Live. Home is a real connection — joined,
//  unsubscribed, watching presence — so Start monitoring is a subscribe, not a
//  connect, and the nursery camera is never woken by opening the app.
//
//  The connection *state* machine (Connecting / Degraded / Interrupted …) is slice 4
//  and lands beside this; what lives here is only which screen the parent is on.
//

import AVFoundation
import Combine
import Foundation
import UIKit

@MainActor
final class ParentSession: ObservableObject {
    enum Phase: Equatable {
        case home
        case live
    }

    @Published private(set) var phase: Phase = .home

    /// Last BATTERY the nursery phone sent.
    @Published private(set) var babyBattery: BatteryReading?

    /// Stream audio only. The alarm is never routed through this (SPEC).
    @Published private(set) var isStreamMuted = false

    /// Media volume was below the floor at the moment monitoring started, and still
    /// is. Clears itself when the volume comes up.
    @Published private(set) var isVolumeTooLow = false

    /// SPEC (slice 11a): the volume floor is answered, not merely warned about. Set at
    /// Start when the volume is too low; cleared by the parent choosing either way.
    /// It gates nothing — a parent may have a real reason to proceed — but it cannot be
    /// missed by accident, which is the point: below the floor, the alarm is disarmed.
    @Published var needsVolumeAcknowledgement = false

    /// When this session's Start was tapped — the "watching 3h 12m" readout.
    @Published private(set) var startedMonitoringAt: Date?

    /// How long since anything crossed the loudness threshold, or `nil` when that is
    /// unknown (muted, a call, no stream) or too short to be worth saying. See
    /// `LoudnessWatch` — it may only ever claim the absence of something loud.
    @Published private(set) var quietFor: TimeInterval?

    /// The permission talk-back needs, asked for once at the first Start — while
    /// the parent is awake and looking at the screen, never at 3am.
    @Published private(set) var isMicrophoneDenied = false

    /// What this parent last asked the nursery camera for. There is no
    /// telemetry coming back the other way, so the toggle reflects the command
    /// and the picture is the confirmation — which is why it resets with the
    /// session rather than persisting into a session it can't verify.
    @Published private(set) var isNightModeRequested = false

    /// SPEC's escalating battery warning for the *baby* device.
    @Published private(set) var batteryWarning: BatteryWarning = .none

    @Published private(set) var isStarting = false

    /// "Cooking mode" — hold the screen awake while the parent is actually watching.
    /// Off by default, and deliberately: the product's premise is a locked phone on
    /// a nightstand, and a screen lit all night is a flat battery by 3am. It exists
    /// for the other case — settling the baby, watching from the sofa — where iOS
    /// dimming mid-watch is just wrong.
    ///
    /// Only ever applied on Live. Home has nothing to look at.
    @Published private(set) var keepsScreenAwake = false

    /// The flag as iOS actually reports it, not as we intended it. Separate from
    /// `keepsScreenAwake` on purpose: if these two ever disagree, something outside
    /// this file owns the idle timer, and that is worth being able to see.
    @Published private(set) var isIdleTimerDisabledByOS = false

    /// Slice-4 machine state, relabelled for the diagnostics footer. The Live
    /// screen observes `connection` directly; this exists because the footer is
    /// built by a view that only observes the session.
    @Published private(set) var machineLabel = "—"

    /// Dev-build override: point the transport at a dead LiveKit URL while the
    /// token server stays up — the only way to *see* Service unreachable as its
    /// own state, separate from a failed token fetch.
    @Published private(set) var isLiveKitBroken = false

    /// Slice-5 alarm phase, relabelled for the diagnostics footer — same shape
    /// as `machineLabel` and for the same reason.
    @Published private(set) var alarmLabel = "—"

    /// This device's half of SPEC's ladder dropped the video subscription —
    /// its own downlink was poor for 13s; audio stays.
    @Published private(set) var isVideoPausedLocally = false

    /// The baby said VIDEO_PAUSED — it stopped its video on its own uplink
    /// signal. Cleared by VIDEO_RESUMED, and at every session start.
    @Published private(set) var isVideoPausedByBaby = false

    /// The ladder's rung, for the diagnostics footer.
    @Published private(set) var degradationLabel = "—"

    /// CAMERA_ERROR received and not yet withdrawn. SPEC: camera failure is
    /// deliberately *not* a connection state — a card over the video area,
    /// audio untouched, no alarm. Video failures are quiet, audio failures are
    /// loud, the same asymmetry as the ladder.
    @Published private(set) var isCameraFailedOnBaby = false

    /// Either side stopped video deliberately — the Live screen shows the
    /// "Video paused to protect audio" card instead of a dead picture.
    var isVideoPaused: Bool { isVideoPausedLocally || isVideoPausedByBaby }

    let transport = TransportService()
    let connection = ConnectionMonitor()
    let alarm = AlarmController()
    let credentials: SessionCredentials

    /// Called when this device has been connected and alone long enough that a
    /// replaced pairing is the likely explanation. Wired to the coordinator.
    var onPairingSuspect: (() async -> Void)?

    private var tickTask: Task<Void, Never>?
    private var machineSink: AnyCancellable?
    private var alarmSink: AnyCancellable?
    private var aloneSince: Date?
    private var lastRevalidate: Date?
    private var missingMediaSince: Date?
    private var lastStartSentAt: Date?
    private var cameraFailedAt: Date?

    /// How long a reported camera failure is believed before arriving frames
    /// are allowed to overrule it — longer than the SFU's frame-rate averaging
    /// window, which outlives the camera it is measuring.
    private static let cameraFailureSettles: TimeInterval = 5

    /// Room-connect retry: index into SPEC's backoff and the next attempt time.
    private var retryIndex = 0
    private var nextRetryAt: Date?

    /// SPEC's ladder, run against this device's *own* downlink — the parent
    /// guards its subscribe leg; the baby guards its own uplink separately, and
    /// no command ever crosses the failing link.
    private var degradation = DegradationPolicy()
    private var lastRung: DegradationRung = .healthy

    /// Edge detector: the baby participant reappearing after an outage.
    private var wasBabyPresent = false

    private var batteryPolicy = BatteryWarningPolicy()

    /// The only thing in this app with a memory. Pure and tested — it is also the only
    /// readout that could lie by omission, by counting a muted stream as a quiet room.
    private var loudness = LoudnessWatch()

    /// The nursery forgets a watcher that hasn't renewed in 12s, so renew well
    /// inside that — two renewals can be lost before the indicator wavers.
    /// Tightened from 20s/45s on device 2026-08-02: "Someone is watching" lagged
    /// a lost parent by most of a minute, and an indicator that can lie for that
    /// long isn't the trust feature SPEC promises. A renewal is a few dozen
    /// bytes; the chatter is nothing.
    private static let startRenewalInterval: TimeInterval = 5

    /// Long enough that a baby device rebooting, or a slow reconnect, resolves on
    /// its own first — this is for the case that never resolves.
    private static let aloneBeforeSuspectingPairing: TimeInterval = 20
    private static let revalidateInterval: TimeInterval = 30
    /// Live, baby in the room, still nothing arriving: it missed the START.
    private static let missingMediaBeforeRestart: TimeInterval = 5

    init(credentials: SessionCredentials) {
        self.credentials = credentials
    }

    /// Presence only — the baby being in the room says nothing about media.
    var isBabyPresent: Bool {
        !transport.remoteIdentities.isEmpty
    }

    // MARK: - Lifecycle

    func start() async {
        guard tickTask == nil else { return }

        transport.onMessage = { [weak self] message, _ in
            self?.handle(message)
        }
        transport.startPolling()

        machineSink = connection.$state
            .map(\.shortLabel)
            .sink { [weak self] label in self?.machineLabel = label }

        alarmSink = alarm.$phase
            .map(\.shortLabel)
            .sink { [weak self] label in self?.alarmLabel = label }

        tickTask = Task { [weak self] in
            // Two cadences on one task, so there is still only one lifetime to manage.
            // The loudness watch samples at 10Hz because the meter is peak-*since-last-
            // read*: at the 1Hz tick we would see one window in ten and could miss a
            // short cry entirely — and a missed cry means the screen over-claims quiet,
            // which is the one direction this readout is not allowed to fail in.
            var subTick = 0
            while !Task.isCancelled {
                self?.sampleLoudness()
                if subTick % 10 == 0 { self?.tick() }
                subTick += 1
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        await transport.connect(url: credentials.url, token: credentials.token, as: .parent)
    }

    /// Tell the nursery phone the pairing is gone, so it leaves its session now
    /// rather than waiting out the alone-timer. Best effort by design: the peer
    /// verifies with the server anyway, and the timer is the backstop when this
    /// never lands.
    func announceUnpaired() async {
        try? await transport.send(.unpaired)
    }

    func stop() async {
        tickTask?.cancel()
        tickTask = nil
        alarm.disarm()
        connection.end()
        UIApplication.shared.isIdleTimerDisabled = false
        transport.stopPolling()
        await transport.disconnect()
    }

    // MARK: - The one required tap

    /// SPEC: never auto-start. Sends START — which wakes publishing on the nursery
    /// phone — then subscribes to the tracks as they appear.
    func startMonitoring() async {
        guard phase == .home, !isStarting else { return }
        isStarting = true

        await requestMicrophoneIfNeeded()
        isVolumeTooLow = MediaVolume.isBelowFloor
        // Unmissable rather than blocking: below the floor the alarm cannot be heard,
        // which is the one condition that silently disarms the safety net — but
        // headphones, a partner asleep, or watching rather than listening are all real
        // reasons to go ahead, so the decision stays with the parent.
        needsVolumeAcknowledgement = isVolumeTooLow
        transport.log("start monitoring — mic \(MicPermission.label)")

        assertStart()
        degradation.begin(at: Date())
        lastRung = .healthy
        isVideoPausedLocally = false
        isVideoPausedByBaby = false
        isCameraFailedOnBaby = false
        cameraFailedAt = nil
        connection.setMicFailed(false)
        isNightModeRequested = false
        batteryPolicy.reset()
        batteryWarning = .none
        transport.setWantsVideo(true)
        transport.setWantsMedia(true)
        // The mic publishes now, muted, so the first talk-back press is an
        // unmute rather than a renegotiation whose setup ate the first words.
        // Only with the permission — the transport must never be what prompts.
        if !isMicrophoneDenied { transport.prewarmTalkback() }
        startedMonitoringAt = Date()
        loudness.begin(at: Date())
        quietFor = nil
        phase = .live
        connection.begin(transport: transport)
        alarm.arm(connection: connection, transport: transport)
        retryIndex = 0
        nextRetryAt = nil
        applyIdleTimer()
        isStarting = false
    }

    /// SPEC: unsubscribe, send STOP, back to Home. STOP tells the nursery phone that
    /// *this* parent stopped watching; the 120s no-watcher rule there is what
    /// actually stops the camera.
    func stopMonitoring() async {
        guard phase == .live else { return }
        alarm.disarm()
        connection.end()
        transport.setWantsMedia(false)
        transport.setWantsVideo(true)
        // A button still held when the session ends must not leave a live mic
        // behind — the one thing press-and-hold exists to guarantee.
        transport.setTalkingBack(false)
        isVideoPausedLocally = false
        isVideoPausedByBaby = false
        isCameraFailedOnBaby = false
        cameraFailedAt = nil
        connection.setMicFailed(false)
        isNightModeRequested = false
        batteryPolicy.reset()
        batteryWarning = .none
        degradationLabel = "—"
        setStreamMuted(false)
        try? await transport.send(.stop)
        lastStartSentAt = nil
        phase = .home
        applyIdleTimer()
        isVolumeTooLow = false
        needsVolumeAcknowledgement = false
        startedMonitoringAt = nil
        loudness.reset()
        quietFor = nil
    }

    func setStreamMuted(_ muted: Bool) {
        isStreamMuted = muted
        transport.setStreamAudioMuted(muted)
    }

    // MARK: - Live controls (SPEC 4)

    /// Press-and-hold. Held only while the button is down, and refused outright
    /// without the permission — SPEC: the control is disabled with a Settings
    /// link, never a prompt in the middle of the night.
    func setTalkingBack(_ talking: Bool) {
        guard !talking || (phase == .live && !isMicrophoneDenied) else { return }
        transport.setTalkingBack(talking)
    }

    /// SPEC's SWITCH_CAMERA. Fire-and-forget: the nursery phone flips its own
    /// camera and the returning picture is the acknowledgement.
    func switchCamera() {
        guard phase == .live else { return }
        transport.log("asked baby to switch camera")
        Task { try? await transport.send(.switchCamera) }
    }

    /// SPEC's NIGHT_MODE toggle — low-light *capture* on the baby device. It
    /// does not touch the nursery screen; the phone in the room is not remotely
    /// controlled beyond its camera.
    func toggleNightMode() {
        guard phase == .live else { return }
        isNightModeRequested.toggle()
        let on = isNightModeRequested
        transport.log(on ? "asked baby for low-light mode" : "asked baby for normal capture")
        Task { try? await transport.send(.nightMode(on: on)) }
    }

    func setKeepsScreenAwake(_ on: Bool) {
        keepsScreenAwake = on
        applyIdleTimer()
    }

    /// One place decides, so the screen can never be left held awake by a screen the
    /// parent has already walked away from. Re-applied every tick rather than only on
    /// transitions, so the flag can't drift.
    ///
    /// The write is guarded because assigning `false` *restarts* the auto-lock
    /// countdown. Re-asserting it once a second would push the deadline out by a
    /// second, every second, and the screen would never lock at all — the bug this
    /// is meant to prevent, caused by the fix for it.
    private func applyIdleTimer() {
        let shouldHoldScreen = phase == .live && keepsScreenAwake
        let current = UIApplication.shared.isIdleTimerDisabled
        isIdleTimerDisabledByOS = current

        guard current != shouldHoldScreen else { return }
        UIApplication.shared.isIdleTimerDisabled = shouldHoldScreen
        isIdleTimerDisabledByOS = UIApplication.shared.isIdleTimerDisabled
        transport.log(shouldHoldScreen ? "screen held awake" : "screen released to auto-lock")
    }

    // MARK: - Internals

    private func handle(_ message: ControlMessage) {
        switch message {
        case let .battery(percent, isCharging):
            babyBattery = BatteryReading(percent: percent, isCharging: isCharging)

        case .videoPaused:
            // The baby stopped its video on its own uplink signal. Nothing to
            // do but say so — the card must never claim an action nobody took.
            transport.log("baby paused video — its uplink is poor")
            isVideoPausedByBaby = true
        case .videoResumed:
            transport.log("baby resumed video")
            isVideoPausedByBaby = false

        case .cameraError:
            // Quiet on purpose: a card, no alarm, no state change. The nursery
            // phone is still listening, and listening is the product.
            transport.log("baby camera failed — audio still live")
            isCameraFailedOnBaby = true
            cameraFailedAt = Date()
        case .cameraRestored:
            transport.log("baby camera restored")
            isCameraFailedOnBaby = false
            cameraFailedAt = nil

        case .micError:
            // Loud on purpose: SPEC routes this into Mic failed, which carries
            // the alarm. The connection can look perfectly healthy while this
            // is true — bytes keep flowing at the Opus DTX floor.
            transport.log("BABY MIC FAILED — audio is dead")
            connection.setMicFailed(true)
        case .micRestored:
            transport.log("baby mic restored")
            connection.setMicFailed(false)

        case .unpaired:
            // The nursery phone was unpaired from its own Settings. Verify
            // rather than obey: the server's 403 is what actually moves this
            // device to its empty state.
            transport.log("peer says unpaired — re-checking")
            Task { await onPairingSuspect?() }

        case .start, .stop, .switchCamera, .nightMode:
            // Parent → Baby only.
            break
        }
    }

    /// The received-level meter is genuinely running. Everything else in this list
    /// produces a level of zero while telling us nothing about the nursery — and zero
    /// that means "we aren't listening" must never be counted as zero that means
    /// "nothing happened".
    private var isMetering: Bool {
        phase == .live
            && transport.isReceivingAudioLevel
            && !isStreamMuted
            && !transport.isCallInterrupted
    }

    private func sampleLoudness() {
        guard phase == .live else { return }
        loudness.update(level: transport.levels.value, isMetering: isMetering, at: Date())
    }

    private func tick() {
        applyIdleTimer()
        quietFor = loudness.quietFor(now: Date())
        checkForReplacedPairing(
            isConnected: transport.isConnected,
            isAlone: transport.remoteIdentities.isEmpty
        )

        let babyJustArrived = isBabyPresent && !wasBabyPresent
        wasBabyPresent = isBabyPresent

        guard phase == .live else {
            missingMediaSince = nil
            return
        }

        keepRoomAlive(now: Date())

        // A baby that just came back missed every START sent during the outage,
        // and its media is what ends the outage on screen — say it now rather
        // than making recovery wait out the renewal clock (up to 20s on device).
        if babyJustArrived {
            assertStart()
        }

        // Renewing the lease. Also, on its own, the recovery path for every way the
        // two devices can lose each other: a baby that restarts comes back in
        // Standby having missed the original START, and a parent that reconnects has
        // been dropped from the nursery's ledger. Both are fixed by saying it again.
        let now = Date()
        if now.timeIntervalSince(lastStartSentAt ?? .distantPast) >= Self.startRenewalInterval {
            assertStart()
        }

        // Faster than the renewal for the case that actually bit on device: the baby
        // is plainly in the room and nothing is arriving, so it is in Standby and
        // missed the START. Don't make the parent wait out a full renewal for that.
        if isBabyPresent, !transport.isSubscribed {
            if let since = missingMediaSince,
               now.timeIntervalSince(since) >= Self.missingMediaBeforeRestart
            {
                missingMediaSince = now
                assertStart()
            } else if missingMediaSince == nil {
                missingMediaSince = now
            }
        } else {
            missingMediaSince = nil
        }

        updateDegradation(now: now)
        updateBatteryWarning(now: now)

        // The latch self-heals against a lost VIDEO_RESUMED: "reliable" delivery
        // doesn't survive the receiver being absent, and a latch that only a
        // message can clear stays stuck forever (seen on device: the card on a
        // fresh session, quality excellent). Frames arriving are the baby
        // plainly sending video, whatever happened to the message.
        if isVideoPausedByBaby, transport.videoFPS > 0 {
            transport.log("video frames arriving — clearing stale baby-paused latch")
            isVideoPausedByBaby = false
        }

        // Same self-heal, same reason: a CAMERA_RESTORED that never arrived
        // would leave a card sitting over live video forever. Frames arriving
        // are direct evidence about the camera specifically — the one thing
        // this latch claims is broken.
        //
        // The delay is the part that had to be learned on device: the SFU's
        // frame rate is averaged over a window, so it still reads non-zero for
        // a second or two after the nursery camera stops — long enough to wipe
        // the latch the instant CAMERA_ERROR arrived, which is why the card
        // never appeared when the baby app was backgrounded (2026-08-02).
        if isCameraFailedOnBaby, transport.videoFPS > 0,
           now.timeIntervalSince(cameraFailedAt ?? .distantPast) >= Self.cameraFailureSettles
        {
            transport.log("video frames arriving — clearing stale camera-failed latch")
            isCameraFailedOnBaby = false
            cameraFailedAt = nil
        }

        // Kept live rather than checked once: a parent who turns the volume up in
        // response to the warning should see it go away.
        //
        // *Amended on device 2026-08-03:* the pill cleared itself and the
        // full-screen moment did not, because only the pill was wired to this
        // clock. So turning the volume up — the one thing the screen asks for —
        // did nothing visible, and "Start anyway" was the only way past a warning
        // whose condition the parent had already fixed. A moment that must be
        // answered has to accept the answer it asked for.
        if isVolumeTooLow, !MediaVolume.isBelowFloor {
            isVolumeTooLow = false
            if needsVolumeAcknowledgement {
                needsVolumeAcknowledgement = false
                // The sheet vanishing while a thumb is on the volume rocker
                // could read as a glitch; the success note says it was the point.
                Haptics.committed()
            }
        }
    }

    /// The parent's half of SPEC's ladder: bad downlink 13s → tell the SFU to
    /// stop forwarding video down this leg, audio stays; good 10s → forward
    /// again. The connection state machine keeps labelling the screen
    /// throughout — this only decides what media to ask the SFU for.
    private func updateDegradation(now: Date) {
        let rung = degradation.update(DegradationSignals(
            quality: transport.ownLinkQuality,
            // Received bytes moving is this leg delivering; the DTX keepalive
            // floor keeps it true in a silent nursery (same reading the
            // connection monitor uses).
            isFlowing: (transport.audioSilence ?? .infinity) < 1.0
        ), at: now)

        if degradationLabel != rung.label { degradationLabel = rung.label }
        guard rung != lastRung else { return }
        lastRung = rung

        if rung == .audioOnly, !isVideoPausedLocally {
            isVideoPausedLocally = true
            transport.log("downlink poor 13s — dropping video to protect audio")
            transport.setWantsVideo(false)
        } else if rung == .healthy, isVideoPausedLocally {
            isVideoPausedLocally = false
            transport.log("downlink recovered — resubscribing video")
            transport.setWantsVideo(true)
        }
    }

    /// SPEC: banner + one soft ping at 20%, ping repeating every 5 minutes from
    /// 10%. The ping is quiet and deliberately unlike the alarm — a battery is a
    /// thing to deal with, not a monitor that has stopped working.
    private func updateBatteryWarning(now: Date) {
        let decision = batteryPolicy.update(babyBattery, at: now)
        if batteryWarning != decision.level {
            transport.log("baby battery warning → \(decision.level.label)")
            batteryWarning = decision.level
        }
        guard decision.shouldPing else { return }
        alarm.softPing()
    }

    private func assertStart() {
        lastStartSentAt = Date()
        Task { try? await transport.send(.start) }
    }

    // MARK: - Room retry (SPEC: Service unreachable auto-retries 5/10/20s, capped 30)

    /// While Live with no room connection, keep trying to connect: once at first
    /// notice, then on SPEC's backoff. The SDK's own reconnect handles blips —
    /// this only acts when the SDK has fully given up (`disconnected`), which is
    /// what the Service unreachable state means on screen. Connecting resets it.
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
        Task { await transport.connect(url: liveKitURL, token: credentials.token, as: .parent) }
    }

    private var liveKitURL: String {
        isLiveKitBroken ? "wss://dead.invalid" : credentials.url
    }

    /// Dev only, reached from the diagnostics footer. Tears the room down and
    /// reconnects against a dead URL (or the real one again), leaving the token
    /// server untouched — the two failure modes must be seen separately.
    func setLiveKitBroken(_ broken: Bool) {
        guard isLiveKitBroken != broken else { return }
        isLiveKitBroken = broken
        transport.log(broken ? "dev: LiveKit URL broken" : "dev: LiveKit URL restored")
        retryIndex = 0
        nextRetryAt = nil
        Task {
            await transport.disconnect()
            await transport.connect(url: liveKitURL, token: credentials.token, as: .parent)
            // disconnect() cleared the transport's intents; restate them.
            if phase == .live { transport.setWantsMedia(true) }
        }
    }

    /// Connected, but in a room of one for far too long. The innocent explanation is
    /// that the other phone is off; the one that never recovers on its own is that
    /// the pairing was replaced and this device is holding a 24h token for a room
    /// nobody else will ever join.
    private func checkForReplacedPairing(isConnected: Bool, isAlone: Bool) {
        guard isConnected, isAlone else {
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

    /// `AVCaptureDevice` rather than `AVAudioSession.requestRecordPermission`: same
    /// microphone permission, one call for every iOS version this app supports, and
    /// not deprecated out from under the build.
    private func requestMicrophoneIfNeeded() async {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            isMicrophoneDenied = await !AVCaptureDevice.requestAccess(for: .audio)
        case .denied, .restricted:
            isMicrophoneDenied = true
        default:
            isMicrophoneDenied = false
        }
    }
}
