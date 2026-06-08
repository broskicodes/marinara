//
//  ThemePreferenceStore.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-08.
//

import Combine
import Foundation
import SwiftUI

@MainActor
final class ThemePreferenceStore: ObservableObject {
    @Published private(set) var preference: EditorColorSchemePreference = .system

    private let userDefaults: UserDefaults
    private let ubiquitousStore: NSUbiquitousKeyValueStore
    private var ubiquitousStoreObserver: NSObjectProtocol?

    private static let editorColorSchemeKey = "editorColorScheme"

    init(
        userDefaults: UserDefaults = .standard,
        ubiquitousStore: NSUbiquitousKeyValueStore = .default
    ) {
        self.userDefaults = userDefaults
        self.ubiquitousStore = ubiquitousStore

        load()

        ubiquitousStoreObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: ubiquitousStore,
            queue: nil
        ) { [weak self] notification in
            let changedKeys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            Task { @MainActor [weak self] in
                self?.handleUbiquitousStoreChange(changedKeys: changedKeys)
            }
        }
    }

    deinit {
        if let ubiquitousStoreObserver {
            NotificationCenter.default.removeObserver(ubiquitousStoreObserver)
        }
    }

    func load() {
        ubiquitousStore.synchronize()

        let storedPreference = preferenceFromCloud() ??
            preferenceFromUserDefaults() ??
            .system

        apply(storedPreference, shouldSyncToCloud: preferenceFromCloud() == nil)
    }

    func refreshFromCloud() {
        ubiquitousStore.synchronize()

        guard let cloudPreference = preferenceFromCloud() else {
            return
        }

        apply(cloudPreference, shouldSyncToCloud: false)
    }

    func toggle(from effectiveColorScheme: ColorScheme) {
        apply(effectiveColorScheme == .dark ? .light : .dark, shouldSyncToCloud: true)
    }

    private func handleUbiquitousStoreChange(changedKeys: [String]?) {
        if let changedKeys, !changedKeys.contains(Self.editorColorSchemeKey) {
            return
        }

        refreshFromCloud()
    }

    private func apply(_ newPreference: EditorColorSchemePreference, shouldSyncToCloud: Bool) {
        preference = newPreference
        userDefaults.set(newPreference.rawValue, forKey: Self.editorColorSchemeKey)

        if shouldSyncToCloud {
            ubiquitousStore.set(newPreference.rawValue, forKey: Self.editorColorSchemeKey)
            ubiquitousStore.synchronize()
        }
    }

    private func preferenceFromCloud() -> EditorColorSchemePreference? {
        ubiquitousStore
            .string(forKey: Self.editorColorSchemeKey)
            .flatMap(EditorColorSchemePreference.init(rawValue:))
    }

    private func preferenceFromUserDefaults() -> EditorColorSchemePreference? {
        userDefaults
            .string(forKey: Self.editorColorSchemeKey)
            .flatMap(EditorColorSchemePreference.init(rawValue:))
    }
}

enum EditorColorSchemePreference: String {
    case system
    case light
    case dark

    func effectiveColorScheme(systemColorScheme: ColorScheme) -> ColorScheme {
        switch self {
        case .system:
            return systemColorScheme
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }
}
