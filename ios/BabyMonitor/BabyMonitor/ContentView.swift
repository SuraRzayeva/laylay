//
//  ContentView.swift
//  BabyMonitor
//
//  Created by Sura Rzayeva  on 31.07.26.
//

import SwiftUI

struct ContentView: View {
    @StateObject private var identity = IdentityStore()

    var body: some View {
        Group {
            switch identity.role {
            case .baby:
                BabyRootView(identity: identity)
            case .parent:
                ParentRootView(identity: identity)
            case nil:
                RoleSelectView(identity: identity)
            }
        }
        // Dark, everywhere, with no way to change it — the app has one appearance
        // because it has one hour (decisions.md, "Dark only"). Forced rather than
        // inherited, so the system flipping to light at 7am can't flash a white screen
        // at a phone that is still running a session.
        .preferredColorScheme(.dark)
    }
}
