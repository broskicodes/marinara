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
    private let localDirectoryURL: URL
    private var directoryURL: URL
    private let userDefaults: UserDefaults
    private let ubiquitousStore: NSUbiquitousKeyValueStore
    private var pendingSaveTask: Task<Void, Never>?
    private var pendingReloadTask: Task<Void, Never>?
    private var directoryPresenter: EntryDirectoryPresenter?
    private var storageMode: StorageMode = .local
    private var hasLoaded = false

    private static let lastSelectedEntryIDKey = "lastSelectedEntryID"
    private static let didMigrateLocalEntriesToICloudKey = "didMigrateLocalEntriesToICloud"
    private static let iCloudContainerIdentifier = "iCloud.dev.brhall.marinara"
    private static let entriesDirectoryName = "Marinara"
    private static let documentsDirectoryName = "Documents"

    init(
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard,
        ubiquitousStore: NSUbiquitousKeyValueStore = .default
    ) {
        self.fileManager = fileManager
        self.userDefaults = userDefaults
        self.ubiquitousStore = ubiquitousStore

        let localDirectoryURL = fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Self.entriesDirectoryName, isDirectory: true)

        self.localDirectoryURL = localDirectoryURL
        self.directoryURL = localDirectoryURL
    }

    deinit {
        pendingSaveTask?.cancel()
        pendingReloadTask?.cancel()
        if let directoryPresenter {
            NSFileCoordinator.removeFilePresenter(directoryPresenter)
        }
    }

    func load() {
        guard !hasLoaded else {
            return
        }

        hasLoaded = true
        ubiquitousStore.synchronize()
        configureStorage()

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

    func refreshFromDisk() {
        guard hasLoaded else {
            return
        }

        flush()
        configureStorage()
        reloadEntriesPreservingSelection()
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

    private func configureStorage() {
        if let cloudContainerURL = fileManager.url(forUbiquityContainerIdentifier: Self.iCloudContainerIdentifier) {
            storageMode = .iCloud
            directoryURL = cloudContainerURL
                .appendingPathComponent(Self.documentsDirectoryName, isDirectory: true)
                .appendingPathComponent(Self.entriesDirectoryName, isDirectory: true)
        } else {
            storageMode = .local
            directoryURL = localDirectoryURL
        }

        ensureDirectoryExists(at: directoryURL)

        if storageMode == .iCloud {
            migrateLocalEntriesToICloudIfNeeded()
        }

        startObservingDirectory()
    }

    private func ensureDirectoryExists(at url: URL) {
        guard !fileManager.fileExists(atPath: url.path) else {
            return
        }

        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            assertionFailure("Could not create Marinara document directory: \(error)")
        }
    }

    private func migrateLocalEntriesToICloudIfNeeded() {
        guard !userDefaults.bool(forKey: Self.didMigrateLocalEntriesToICloudKey) else {
            return
        }

        let localURLs = entryURLs(in: localDirectoryURL)

        for localURL in localURLs {
            let targetURL = directoryURL.appendingPathComponent(localURL.lastPathComponent, isDirectory: false)

            guard !fileManager.fileExists(atPath: targetURL.path) else {
                continue
            }

            do {
                try fileManager.copyItem(at: localURL, to: targetURL)
            } catch {
                assertionFailure("Could not migrate local note entry to iCloud: \(error)")
            }
        }

        userDefaults.set(true, forKey: Self.didMigrateLocalEntriesToICloudKey)
    }

    private func loadEntries() -> [NoteEntry] {
        let urls = entryURLs(in: directoryURL)

        return urls
            .compactMap { url in
                beginDownloadingUbiquitousItemIfNeeded(at: url)
                let content = readText(at: url)
                return NoteEntry.fromFile(url: url, content: content)
            }
    }

    private func entryURLs(in directoryURL: URL) -> [URL] {
        ((try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? [])
        .filter { $0.pathExtension == NoteEntry.fileExtension }
    }

    private func loadText(for entry: NoteEntry) -> String {
        let url = url(for: entry)
        beginDownloadingUbiquitousItemIfNeeded(at: url)
        return readText(at: url)
    }

    private func lastSelectedEntry(in entries: [NoteEntry]) -> NoteEntry? {
        guard let idString = ubiquitousStore.string(forKey: Self.lastSelectedEntryIDKey) ??
                userDefaults.string(forKey: Self.lastSelectedEntryIDKey),
              let id = UUID(uuidString: idString) else {
            return nil
        }

        return entries.first { $0.id == id }
    }

    private func rememberSelectedEntryID(_ id: NoteEntry.ID) {
        userDefaults.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
        ubiquitousStore.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
        ubiquitousStore.synchronize()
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
            mirrorToLocalDirectoryIfNeeded(entry: entries[index], text: text)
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

            self?.pendingSaveTask = nil
            self?.saveSelectedEntry()
        }
    }

    private func scheduleReloadFromExternalChange() {
        guard hasLoaded, pendingSaveTask == nil else {
            return
        }

        pendingReloadTask?.cancel()
        pendingReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, self?.pendingSaveTask == nil else {
                return
            }

            self?.pendingReloadTask = nil
            self?.reloadEntriesPreservingSelection()
        }
    }

    private func reloadEntriesPreservingSelection() {
        let loadedEntries = loadEntries()
            .sorted { lhs, rhs in
                lhs.updatedAt > rhs.updatedAt
            }

        entries = loadedEntries

        guard !loadedEntries.isEmpty else {
            createNewEntry(savingCurrentEntry: false)
            return
        }

        let selectedEntry = selectedEntryID.flatMap { id in
            loadedEntries.first { $0.id == id }
        } ?? lastSelectedEntry(in: loadedEntries) ?? loadedEntries.first

        guard let selectedEntry else {
            return
        }

        selectedEntryID = selectedEntry.id
        rememberSelectedEntryID(selectedEntry.id)
        text = loadText(for: selectedEntry)
    }

    private func startObservingDirectory() {
        if let directoryPresenter {
            NSFileCoordinator.removeFilePresenter(directoryPresenter)
        }

        let presenter = EntryDirectoryPresenter(url: directoryURL) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleReloadFromExternalChange()
            }
        }

        directoryPresenter = presenter
        NSFileCoordinator.addFilePresenter(presenter)
    }

    private func beginDownloadingUbiquitousItemIfNeeded(at url: URL) {
        guard storageMode == .iCloud else {
            return
        }

        try? fileManager.startDownloadingUbiquitousItem(at: url)
    }

    private func readText(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func mirrorToLocalDirectoryIfNeeded(entry: NoteEntry, text: String) {
        guard storageMode == .iCloud else {
            return
        }

        ensureDirectoryExists(at: localDirectoryURL)

        let localURL = localDirectoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
        try? text.write(to: localURL, atomically: true, encoding: .utf8)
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

private enum StorageMode {
    case iCloud
    case local
}

private nonisolated final class EntryDirectoryPresenter: NSObject, NSFilePresenter {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue

    private let onChange: () -> Void

    init(url: URL, onChange: @escaping () -> Void) {
        self.presentedItemURL = url

        let operationQueue = OperationQueue()
        operationQueue.maxConcurrentOperationCount = 1
        self.presentedItemOperationQueue = operationQueue

        self.onChange = onChange
        super.init()
    }

    func presentedItemDidChange() {
        onChange()
    }

    func presentedSubitemDidAppear(at url: URL) {
        onChange()
    }

    func presentedSubitemDidChange(at url: URL) {
        onChange()
    }

    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) {
        onChange()
    }

    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        onChange()
        completionHandler(nil)
    }
}
