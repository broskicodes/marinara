//
//  marinaraApp.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import SwiftUI

struct NewEntryActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var newEntryAction: (() -> Void)? {
        get { self[NewEntryActionKey.self] }
        set { self[NewEntryActionKey.self] = newValue }
    }
}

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
        .commands {
            NewEntryCommands()
        }
        #else
        WindowGroup {
            ContentView()
        }
        #endif
    }
}

#if os(macOS)
struct NewEntryCommands: Commands {
    @FocusedValue(\.newEntryAction) private var newEntryAction

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Entry") {
                newEntryAction?()
            }
            .keyboardShortcut("n", modifiers: [.command])
            .disabled(newEntryAction == nil)
        }
    }
}
#endif
