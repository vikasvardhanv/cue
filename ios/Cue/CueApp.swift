//
//  CueApp.swift
//  Cue
//
//  Cue is a keyboard, so this app is mostly a setup guide with a server light
//  on it. Everything it can usefully do happens in the keyboard extension.
//

import SwiftUI

@main
struct CueApp: App {

    @StateObject private var model = CueAppModel()

    var body: some Scene {
        WindowGroup {
            CueRootView()
                .environmentObject(model)
        }
    }
}
