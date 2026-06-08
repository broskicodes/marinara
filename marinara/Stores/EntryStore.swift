//
//  EntryStore.swift
//  marinara
//
//  Created by Braeden Hall on 2026-06-07.
//

import Combine
import Foundation

@MainActor
final class EntryStore: ObservableObject {
    @Published private(set) var entries: [NoteEntry] = []
    @Published private(set) var selectedEntryID: NoteEntry.ID?
    @Published private(set) var text: String = ""

    private let fileManager: FileManager
    private let directoryURL: URL
    private let userDefaults: UserDefaults
    private var pendingSaveTask: Task<Void, Never>?
    private var hasLoaded = false

    private static let lastSelectedEntryIDKey = "lastSelectedEntryID"

    init(fileManager: FileManager = .default, userDefaults: UserDefaults = .standard) {
        self.fileManager = fileManager
        self.userDefaults = userDefaults
        self.directoryURL = fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Marinara", isDirectory: true)
    }

    deinit {
        pendingSaveTask?.cancel()
    }

    func load() {
        guard !hasLoaded else {
            return
        }

        hasLoaded = true
        ensureDirectoryExists()

        let loadedEntries = loadEntries()
            .sorted { lhs, rhs in
                lhs.updatedAt > rhs.updatedAt
            }

        entries = loadedEntries

        guard !loadedEntries.isEmpty else {
            createNewEntry(savingCurrentEntry: false)
            return
        }

        if let lastEntry = lastSelectedEntry(in: loadedEntries) ?? loadedEntries.first,
           isEmptyEntry(lastEntry) {
            selectEntry(lastEntry, savingCurrentEntry: false)
        } else {
            createNewEntry(savingCurrentEntry: false)
        }
    }

    func updateText(_ newText: String) {
        text = newText
        updateSelectedEntryPreview(updatedAt: Date())
        scheduleSave()
    }

    func createNewEntry(savingCurrentEntry: Bool = true) {
        if savingCurrentEntry {
            flush()
        }

        let newEntry = NoteEntry.create()
        entries.insert(newEntry, at: 0)
        selectedEntryID = newEntry.id
        rememberSelectedEntryID(newEntry.id)
        text = ""
        saveSelectedEntry()
    }

    func selectEntry(_ entry: NoteEntry, savingCurrentEntry: Bool = true) {
        guard selectedEntryID != entry.id else {
            return
        }

        if savingCurrentEntry {
            flush()
        }

        selectedEntryID = entry.id
        rememberSelectedEntryID(entry.id)
        text = loadText(for: entry)
    }

    func flush() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveSelectedEntry()
    }

    private func ensureDirectoryExists() {
        guard !fileManager.fileExists(atPath: directoryURL.path) else {
            return
        }

        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            assertionFailure("Could not create Marinara document directory: \(error)")
        }
    }

    private func loadEntries() -> [NoteEntry] {
        let urls = (try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        return urls
            .filter { $0.pathExtension == NoteEntry.fileExtension }
            .compactMap { url in
                let content = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                return NoteEntry.fromFile(url: url, content: content)
            }
    }

    private func loadText(for entry: NoteEntry) -> String {
        let url = url(for: entry)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func lastSelectedEntry(in entries: [NoteEntry]) -> NoteEntry? {
        guard let idString = userDefaults.string(forKey: Self.lastSelectedEntryIDKey),
              let id = UUID(uuidString: idString) else {
            return nil
        }

        return entries.first { $0.id == id }
    }

    private func rememberSelectedEntryID(_ id: NoteEntry.ID) {
        userDefaults.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
    }

    private func isEmptyEntry(_ entry: NoteEntry) -> Bool {
        loadText(for: entry)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private func saveSelectedEntry() {
        guard let selectedEntryID,
              let index = entries.firstIndex(where: { $0.id == selectedEntryID }) else {
            return
        }

        let now = Date()
        entries[index].updatedAt = now
        entries[index].preview = NoteEntry.preview(for: text)

        let url = url(for: entries[index])
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            assertionFailure("Could not save note entry: \(error)")
        }

        sortEntriesByUpdatedDate()
    }

    private func updateSelectedEntryPreview(updatedAt: Date) {
        guard let selectedEntryID,
              let index = entries.firstIndex(where: { $0.id == selectedEntryID }) else {
            return
        }

        entries[index].updatedAt = updatedAt
        entries[index].preview = NoteEntry.preview(for: text)
        sortEntriesByUpdatedDate()
    }

    private func scheduleSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else {
                return
            }

            self?.saveSelectedEntry()
        }
    }

    private func sortEntriesByUpdatedDate() {
        entries.sort { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }
    }

    private func url(for entry: NoteEntry) -> URL {
        directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
    }
}
