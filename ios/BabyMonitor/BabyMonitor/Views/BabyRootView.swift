//
//  BabyRootView.swift
//  BabyMonitor
//
//  The nursery phone's flow: pairing → camera/mic check → standby ↔ live.
//

import SwiftUI
import UIKit

struct BabyRootView: View {
    @ObservedObject var identity: IdentityStore
    @StateObject private var coordinator: PairingCoordinator

    /// Re-pairing from the nursery device. SPEC's trust boundary is exactly this:
    /// reaching the code requires physical access to the baby phone.
    @State private var isShowingCodeAgain = false

    /// The camera/mic check, asked for again from Standby. Same shape as the
    /// pairing code above, and for the same reason: the check needs the camera
    /// and the microphone to itself, so the session has to be out of the way
    /// rather than merely covered up.
    @State private var isCheckingAgain = false

    /// The pairing whose check was confirmed *in this run*. The confirmation is
    /// also written to UserDefaults, but a defaults write redraws nothing — this
    /// is the state change that actually puts Standby on screen.
    @State private var confirmedRoom: String?

    init(identity: IdentityStore) {
        self.identity = identity
        _coordinator = StateObject(
            wrappedValue: PairingCoordinator(deviceID: identity.deviceID, role: .baby)
        )
    }

    var body: some View {
        Group {
            if isShowingCodeAgain {
                BabyPairingView(
                    deviceID: identity.deviceID,
                    // Straight back to where it came from, changing nothing. If
                    // the pairing died while the code was up, Standby finds that
                    // out on its own through the 403 path that already exists —
                    // the same one an unpair from the parent uses.
                    onBack: { isShowingCodeAgain = false }
                ) {
                    isShowingCodeAgain = false
                    await coordinator.refresh()
                }
            } else {
                switch coordinator.phase {
                case .checking:
                    checking
                case .unpaired:
                    BabyPairingView(
                        deviceID: identity.deviceID,
                        onSwitchRole: { identity.clearRole() }
                    ) {
                        await coordinator.refresh()
                    }
                case let .paired(credentials):
                    // SPEC's step 3, before Standby — and only once per
                    // pairing. A nursery phone that reboots at 3am has to come
                    // back monitoring on its own; a confirmation screen it
                    // waits behind forever would be the quiet death this whole
                    // product exists to prevent.
                    if isCheckPending(credentials.room) {
                        BabyCheckView(room: credentials.room) {
                            confirmedRoom = credentials.room
                            isCheckingAgain = false
                        }
                    } else {
                        BabySessionView(
                            credentials: credentials,
                            deviceID: identity.deviceID,
                            onRecheckPairing: { await coordinator.refresh() },
                            onRevalidatePairing: { await coordinator.revalidate() },
                            onUnpairDevice: { await coordinator.unpair() },
                            onShowPairingCode: { isShowingCodeAgain = true },
                            onCheckCameraAndMic: { isCheckingAgain = true },
                            onSwitchRole: { identity.clearRole() }
                        )
                        // A new pairing is a new room: rebuild rather than reconnect
                        // a service that is already holding the old one.
                        .id(credentials.room)
                    }
                case let .problem(message):
                    ServerProblemView(message: message) { await coordinator.refresh() }
                }
            }
        }
        .task {
            // Covers pairing too: a screen that sleeps can't be scanned, and a
            // baby device that sleeps stops capturing.
            UIApplication.shared.isIdleTimerDisabled = true
            await coordinator.refresh()
        }
    }

    /// SPEC's step 3 runs once per pairing, plus whenever it is asked for from
    /// Standby. A new pairing means a new room id, so re-pairing a nursery
    /// phone asks again — and a phone that has already been checked reboots
    /// straight back into monitoring, which is the whole point of it being
    /// once.
    private func isCheckPending(_ room: String) -> Bool {
        if isCheckingAgain { return true }
        if confirmedRoom == room { return false }
        return !CameraMicCheck.isConfirmed(room: room)
    }

    private var checking: some View {
        VStack(spacing: Space.md) {
            ProgressView().tint(Night.lavender)
            Text("Checking pairing…")
                .font(NightType.guidance)
                .foregroundStyle(Night.inkDim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
    }
}
