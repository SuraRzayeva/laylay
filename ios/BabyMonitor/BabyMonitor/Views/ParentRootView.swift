//
//  ParentRootView.swift
//  BabyMonitor
//
//  The parent phone's flow: scan → home ↔ live.
//

import SwiftUI

struct ParentRootView: View {
    @ObservedObject var identity: IdentityStore
    @StateObject private var coordinator: PairingCoordinator

    init(identity: IdentityStore) {
        self.identity = identity
        _coordinator = StateObject(
            wrappedValue: PairingCoordinator(deviceID: identity.deviceID, role: .parent)
        )
    }

    var body: some View {
        Group {
            switch coordinator.phase {
            case .checking:
                checking
            case .unpaired:
                ParentPairingHomeView(
                    parentID: identity.deviceID,
                    lostPairing: coordinator.lostPairing,
                    onSwitchRole: { identity.clearRole() }
                ) {
                    await coordinator.refresh()
                }
            case let .paired(credentials):
                ParentSessionView(
                    credentials: credentials,
                    deviceID: identity.deviceID,
                    onRecheckPairing: { await coordinator.refresh() },
                    onRevalidatePairing: { await coordinator.revalidate() },
                    onUnpairDevice: { await coordinator.unpair() },
                    onSwitchRole: { identity.clearRole() }
                )
                .id(credentials.room)
            case let .problem(message):
                ServerProblemView(message: message) { await coordinator.refresh() }
            }
        }
        .task { await coordinator.refresh() }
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
