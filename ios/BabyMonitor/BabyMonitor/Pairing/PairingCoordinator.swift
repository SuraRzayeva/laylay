//
//  PairingCoordinator.swift
//  BabyMonitor
//
//  Decides which of the three things a role can be doing: still asking, not
//  paired, or holding credentials for its room.
//
//  Paired-ness is never cached locally. The server is asked on every launch, so
//  a reinstall (same Keychain UUID) walks straight back into its pairing, and a
//  device whose pairing was replaced finds out the moment it asks.
//

import Combine
import Foundation

@MainActor
final class PairingCoordinator: ObservableObject {
    enum Phase: Equatable {
        case checking
        case unpaired
        case paired(SessionCredentials)
        case problem(String)
    }

    @Published private(set) var phase: Phase = .checking

    /// True when this run of the app held credentials and then found itself
    /// unpaired — i.e. another phone took the pairing. Lets the empty state say
    /// "no longer paired" rather than "not paired yet". After a relaunch the app
    /// genuinely can't tell the two apart, and doesn't pretend to.
    @Published private(set) var lostPairing = false

    let deviceID: String
    let role: AppRole

    private let service: PairingService
    private var everPaired = false

    init(deviceID: String, role: AppRole) {
        self.deviceID = deviceID
        self.role = role
        service = PairingService()
    }

    /// Re-asks the server for credentials *without* tearing the current session
    /// down. Only a genuinely different room changes anything on screen.
    ///
    /// This exists because a pairing can be replaced while both devices are running,
    /// and neither finds out: each keeps a 24h token for the room it fetched at
    /// launch. Both then sit in rooms of one, connected and alone, forever. A device
    /// that can't see its peer asks the server whether the room moved under it.
    func revalidate() async {
        guard case let .paired(current) = phase else { return }

        do {
            try await service.register(deviceID: deviceID, role: role)
            let credentials = try await service.sessionToken(deviceID: deviceID)
            guard credentials.room != current.room else { return }
            phase = .paired(credentials)
        } catch PairingError.unpaired {
            lostPairing = everPaired
            phase = .unpaired
        } catch {
            // A flaky token request is not a pairing change: leave the session alone.
        }
    }

    /// Deliberate unpair from Settings. Deletes the record, then leaves the
    /// caller to disconnect and `refresh()` — which lands on `.unpaired` through
    /// the same 403 path a replaced pairing takes. Returns a message on failure,
    /// `nil` on success.
    ///
    /// `everPaired` is cleared on purpose: this device was not displaced, it was
    /// unpaired on request, so the empty state should read "not paired yet"
    /// rather than accusing another phone of taking the pairing.
    func unpair() async -> String? {
        do {
            try await service.unpair(deviceID: deviceID)
        } catch let error as PairingError {
            return error.localizedDescription
        } catch {
            return PairingError.serverUnreachable.localizedDescription
        }

        everPaired = false
        lostPairing = false
        return nil
    }

    func refresh() async {
        phase = .checking

        do {
            try await service.register(deviceID: deviceID, role: role)
            let credentials = try await service.sessionToken(deviceID: deviceID)
            everPaired = true
            phase = .paired(credentials)
        } catch PairingError.unpaired {
            lostPairing = everPaired
            phase = .unpaired
        } catch let error as PairingError {
            phase = .problem(error.localizedDescription)
        } catch {
            phase = .problem(PairingError.serverUnreachable.localizedDescription)
        }
    }
}
