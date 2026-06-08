//
//  marinaraApp.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

@main
struct marinaraApp: App {
    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            ContentView()
                .toolbar(.hidden, for: .windowToolbar)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 650)
        .windowToolbarStyle(.unifiedCompact)
        #else
        WindowGroup {
            ContentView()
        }
        #endif
    }
}
