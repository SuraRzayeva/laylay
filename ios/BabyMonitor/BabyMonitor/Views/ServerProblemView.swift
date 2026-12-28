//
//  ServerProblemView.swift
//  BabyMonitor
//
//  "Can't reach the token server." Shared by both roles.
//
//  This is an error with a retry button, not a connection state — the connection
//  state machine in slice 4 is about the *room*, and the two must never be
//  confused on screen or in a demo.
//

import SwiftUI

struct ServerProblemView: View {
    let message: String
    var onRetry: () async -> Void

    @State private var isRetrying = false

    var body: some View {
        VStack(spacing: Space.lg) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                .font(.system(size: 46, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Night.peach)

            Text("Can't reach the service")
                .font(NightType.status)
                .multilineTextAlignment(.center)

            Text(message)
                .font(NightType.guidance)
                .multilineTextAlignment(.center)
                .foregroundStyle(Night.inkDim)

            // Which host it failed against. Kept whatever the diagnostics flag says:
            // this screen *is* the diagnostic, and the one fact worth having here is
            // where it was trying to go.
            Text(ServerConfig.host)
                .font(NightType.evidence)
                .foregroundStyle(Night.inkFaint)

            Button {
                isRetrying = true
                Task {
                    await onRetry()
                    isRetrying = false
                }
            } label: {
                Text(isRetrying ? "Retrying…" : "Retry")
                    .font(NightType.guidance.weight(.semibold))
                    .foregroundStyle(Night.ink)
                    .padding(.horizontal, Space.xl)
                    .padding(.vertical, 14)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Night.lavender.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(isRetrying)
            .padding(.top, Space.sm)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Night.ground)
    }
}
