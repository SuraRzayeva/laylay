//
//  AlarmController.swift
//  BabyMonitor
//
//  The audible side of the alarm: polls the connection monitor, feeds the pure
//  AlarmMachine, and drives AlarmTone off its decisions. All alarm *logic* lives
//  in the machine; this file only carries signals to it and sound out of it —
//  the same split as ConnectionMonitor around the state machine.
//
//  Armed for the whole Live session. While armed it also plays the silence
//  keepalive: iOS keeps a backgrounded app alive because it is *playing*
//  something, and when the connection dies there is nothing else left playing —
//  this loop is what the locked-phone alarm rides on (decisions.md).
//

import Combine
import Foundation

@MainActor
final class AlarmController: ObservableObject {
    @Published private(set) var phase: AlarmPhase = .idle

    /// Slice 6's Settings toggle writes this key. Read per tick so the toggle
    /// applies mid-outage; unset means on — the safe value (SPEC).
    static let escalateToSirenKey = "settings.escalateToSiren"

    private var machine = AlarmMachine()
    private let tone = AlarmTone()
    private var tickTask: Task<Void, Never>?
    private weak var connection: ConnectionMonitor?
    private weak var transport: TransportService?
    private var isSirenOn = false

    private var escalatesToSiren: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: Self.escalateToSirenKey) == nil
            ? true
            : defaults.bool(forKey: Self.escalateToSirenKey)
    }

    /// Called on Start monitoring, alongside `connection.begin`. The transport
    /// is only the shared on-device log — one log, one clock.
    func arm(connection: ConnectionMonitor, transport: TransportService) {
        disarm()
        self.connection = connection
        self.transport = transport
        tone.startKeepalive()
        log("armed — silence keepalive on")

        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// Called on Stop monitoring and session teardown. Everything forgotten.
    func disarm() {
        tickTask?.cancel()
        tickTask = nil
        tone.stop()
        tone.stopKeepalive()
        isSirenOn = false
        machine = AlarmMachine()
        if phase != .idle {
            log("disarmed")
            phase = .idle
        }
        connection = nil
    }

    /// Any tap on the alarm screen — 5 quiet minutes, then the alarm returns
    /// if the same outage persists.
    func silence() {
        machine.silence(at: Date())
        log("silenced by tap — 5 min")
        tick()
    }

    /// The battery warning's soft ping, played on the same held audio session as
    /// everything else here — one owner of sound, so nothing can play over the
    /// alarm. Skipped while the alarm is actually sounding: a battery ping under
    /// a siren is noise, and the siren is the more urgent of the two.
    func softPing() {
        guard phase != .sounding, transport?.isCallInterrupted != true else { return }
        tone.ping()
        log("battery ping")
    }

    /// Hold 3s — quiet for the remainder of this outage. Recovery re-arms.
    func stopForOutage() {
        machine.stopForOutage()
        log("stopped by hold — rest of this outage")
        tick()
    }

    private func tick() {
        guard let connection else { return }

        // SPEC: no alarm during the call itself — iOS owns the audio session
        // and the parent is demonstrably awake on this phone. The outage clock
        // is deliberately untouched: it lives in the machine, and if the outage
        // outlives the call, the schedule resumes where it would have been.
        if transport?.isCallInterrupted == true {
            if isSirenOn {
                isSirenOn = false
                tone.stopSiren()
            }
            return
        }

        // Self-heal the keepalive: an interruption or a route change can stop
        // the silence loop without a word, and the locked-phone alarm rides on
        // it. A no-op while it is already playing.
        tone.startKeepalive()

        let decision = machine.update(
            state: connection.state,
            hasMediaFlowed: connection.hasMediaFlowed,
            outageHint: connection.silenceStartedAt,
            escalatesToSiren: escalatesToSiren,
            now: Date()
        )

        if decision.playChime {
            tone.chime()
            log("chime")
        }
        if decision.sirenOn != isSirenOn {
            isSirenOn = decision.sirenOn
            if isSirenOn {
                tone.startSiren()
                log("siren on")
            } else {
                tone.stopSiren()
            }
        }
        if decision.phase != phase {
            log("→ \(decision.phase.shortLabel)")
            phase = decision.phase
        }
    }

    private func log(_ message: String) {
        transport?.log("alarm: \(message)")
    }
}
