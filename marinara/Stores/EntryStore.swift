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
    @Published private(set) var lockedEntryIDs: Set<NoteEntry.ID> = []

    private let fileManager: FileManager
    private let localDirectoryURL: URL
    private var directoryURL: URL
    private let userDefaults: UserDefaults
    private let ubiquitousStore: NSUbiquitousKeyValueStore
    private let deviceID: String
    private var startupLoadTask: Task<Void, Never>?
    private var pendingSaveTask: Task<Void, Never>?
    private var pendingDiskWriteTask: Task<Void, Never>?
    private var pendingReloadTask: Task<Void, Never>?
    private var lockHeartbeatTask: Task<Void, Never>?
    private var directoryPresenter: EntryDirectoryPresenter?
    private var lockObserver: NSObjectProtocol?
    private var storageMode: StorageMode = .local
    private var activeLockEntryID: NoteEntry.ID?
    private var hasLoaded = false
    private var isLoading = false
    private var hasUnsavedTextChanges = false
    private var textRevision = 0
    private var ignoreDirectoryChangesUntil: Date?

    private static let lastSelectedEntryIDKey = "lastSelectedEntryID"
    private static let didMigrateLocalEntriesToICloudKey = "didMigrateLocalEntriesToICloud"
    private static let deviceIDKey = "deviceID"
    private static let entryLockKeyPrefix = "entryLock."
    private static let iCloudContainerIdentifier = "iCloud.dev.brhall.marinara"
    private static let entriesDirectoryName = "Marinara"
    private static let documentsDirectoryName = "Documents"
    private static let lockLeaseDuration: TimeInterval = 120
    private static let lockHeartbeatInterval: Duration = .seconds(15)
    private static let entryPreviewReadLimit = 16 * 1024
    private static let emptyEntryReadChunkSize = 4 * 1024
    private static let localMutationReloadSuppressionDuration: TimeInterval = 3.0

    init(
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard,
        ubiquitousStore: NSUbiquitousKeyValueStore = .default
    ) {
        self.fileManager = fileManager
        self.userDefaults = userDefaults
        self.ubiquitousStore = ubiquitousStore

        if let existingDeviceID = userDefaults.string(forKey: Self.deviceIDKey) {
            self.deviceID = existingDeviceID
        } else {
            let newDeviceID = UUID().uuidString
            userDefaults.set(newDeviceID, forKey: Self.deviceIDKey)
            self.deviceID = newDeviceID
        }

        let localDirectoryURL = fileManager
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Self.entriesDirectoryName, isDirectory: true)

        self.localDirectoryURL = localDirectoryURL
        self.directoryURL = localDirectoryURL

        lockObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: ubiquitousStore,
            queue: nil
        ) { [weak self] notification in
            let changedKeys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            Task { @MainActor [weak self] in
                self?.handleLockStoreChange(changedKeys: changedKeys)
            }
        }
    }

    deinit {
        startupLoadTask?.cancel()
        pendingSaveTask?.cancel()
        pendingReloadTask?.cancel()
        lockHeartbeatTask?.cancel()
        if let directoryPresenter {
            NSFileCoordinator.removeFilePresenter(directoryPresenter)
        }
        if let lockObserver {
            NotificationCenter.default.removeObserver(lockObserver)
        }
    }

    func load() {
        guard !hasLoaded else {
            return
        }

        hasLoaded = true
        isLoading = true

        let localDirectoryURL = localDirectoryURL
        let iCloudContainerIdentifier = Self.iCloudContainerIdentifier
        let documentsDirectoryName = Self.documentsDirectoryName
        let entriesDirectoryName = Self.entriesDirectoryName
        let entryPreviewReadLimit = Self.entryPreviewReadLimit
        let didMigrateLocalEntriesToICloud = userDefaults.bool(forKey: Self.didMigrateLocalEntriesToICloudKey)
        let lastSelectedEntryID = rememberedSelectedEntryID()

        startupLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = EntryFileIO.loadStartupEntries(
                localDirectoryURL: localDirectoryURL,
                iCloudContainerIdentifier: iCloudContainerIdentifier,
                documentsDirectoryName: documentsDirectoryName,
                entriesDirectoryName: entriesDirectoryName,
                entryPreviewReadLimit: entryPreviewReadLimit,
                didMigrateLocalEntriesToICloud: didMigrateLocalEntriesToICloud,
                lastSelectedEntryID: lastSelectedEntryID
            )

            guard !Task.isCancelled else {
                return
            }

            await MainActor.run { [weak self] in
                self?.applyStartupLoad(result)
            }
        }
    }

    func refreshFromDisk() {
        guard hasLoaded, !isLoading else {
            return
        }

        if activeLockEntryID != nil {
            flush()
        }

        configureStorage()
        reloadEntriesPreservingSelection()
    }

    func prepareForScenePause() {
        // Keep the edit lock leased through transient inactive/background transitions.
        // If the app is really gone, the heartbeat stops and the lease expires.
        flush()
    }

    func updateText(_ newText: String) {
        guard text != newText else {
            return
        }

        text = newText
        hasUnsavedTextChanges = true
        textRevision += 1
        scheduleSave()
    }

    func createNewEntry(
        savingCurrentEntry: Bool = true,
        reusingExistingBlankEntry: Bool = true
    ) {
        if savingCurrentEntry {
            flush()
        }

        if reusingExistingBlankEntry,
           let blankEntry = firstBlankEntry(in: entries),
           activateEntry(blankEntry, savingCurrentEntry: false) {
            return
        }

        let newEntry = NoteEntry.create()
        let previousEntryID = selectedEntryID

        guard acquireLock(for: newEntry.id) else {
            return
        }

        if let previousEntryID, previousEntryID != newEntry.id {
            releaseLock(for: previousEntryID)
        }

        entries.insert(newEntry, at: 0)
        selectedEntryID = newEntry.id
        rememberSelectedEntryID(newEntry.id)
        text = ""
        hasUnsavedTextChanges = false
        textRevision += 1
        saveSelectedEntry(force: true)
    }

    func selectEntry(_ entry: NoteEntry, savingCurrentEntry: Bool = true) {
        _ = activateEntry(entry, savingCurrentEntry: savingCurrentEntry)
    }

    func deleteEntry(_ entry: NoteEntry) {
        guard !isEntryLocked(entry) else {
            return
        }

        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        pendingReloadTask?.cancel()
        pendingReloadTask = nil

        let wasSelected = selectedEntryID == entry.id
        if !wasSelected {
            saveSelectedEntry()
        }

        removeEntryFile(entry, from: directoryURL)
        if directoryURL.path != localDirectoryURL.path {
            removeEntryFile(entry, from: localDirectoryURL)
        }
        releaseLock(for: entry.id)

        entries.removeAll { $0.id == entry.id }

        guard wasSelected else {
            return
        }

        if let blankEntry = firstBlankEntry(in: entries) {
            selectEntry(blankEntry, savingCurrentEntry: false)
        } else {
            createNewEntry(savingCurrentEntry: false)
        }
    }

    func flush() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        saveSelectedEntry()
    }

    func isEntryLocked(_ entry: NoteEntry) -> Bool {
        lockedEntryIDs.contains(entry.id)
    }

    private func applyStartupLoad(_ result: StartupLoadResult) {
        startupLoadTask = nil
        isLoading = false
        storageMode = result.storageMode
        directoryURL = result.directoryURL

        if result.didMigrateLocalEntriesToICloud {
            userDefaults.set(true, forKey: Self.didMigrateLocalEntriesToICloudKey)
        }

        entries = result.entries
        startObservingDirectory()
        refreshLockedEntryIDs()

        guard !entries.isEmpty else {
            createNewEntry(savingCurrentEntry: false, reusingExistingBlankEntry: false)
            return
        }

        guard let selectedEntryID = result.selectedEntryID,
              let selectedEntry = entries.first(where: { $0.id == selectedEntryID }),
              canOpenEntry(selectedEntry),
              acquireLock(for: selectedEntry.id) else {
            createNewEntry(savingCurrentEntry: false, reusingExistingBlankEntry: false)
            return
        }

        self.selectedEntryID = selectedEntry.id
        rememberSelectedEntryID(selectedEntry.id)
        text = result.selectedText ?? ""
        hasUnsavedTextChanges = false
        textRevision += 1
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
                let content = readTextPrefix(at: url, byteLimit: Self.entryPreviewReadLimit)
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
        guard let id = rememberedSelectedEntryID() else {
            return nil
        }

        return entries.first { $0.id == id && canOpenEntry($0) }
    }

    private func rememberedSelectedEntryID() -> NoteEntry.ID? {
        let idString = ubiquitousStore.string(forKey: Self.lastSelectedEntryIDKey) ??
            userDefaults.string(forKey: Self.lastSelectedEntryIDKey)

        return idString.flatMap(UUID.init(uuidString:))
    }

    private func startupBlankEntry(in entries: [NoteEntry]) -> NoteEntry? {
        if let lastEntry = lastSelectedEntry(in: entries),
           isEmptyEntry(lastEntry),
           canOpenEntry(lastEntry) {
            return lastEntry
        }

        return firstBlankEntry(in: entries)
    }

    private func firstBlankEntry(in entries: [NoteEntry]) -> NoteEntry? {
        entries.first { canOpenEntry($0) && isEmptyEntry($0) }
    }

    private func canOpenEntry(_ entry: NoteEntry) -> Bool {
        !isLockedByOtherDevice(entry.id)
    }

    private func activateEntry(
        _ entry: NoteEntry,
        savingCurrentEntry: Bool,
        forceReload: Bool = false
    ) -> Bool {
        if selectedEntryID == entry.id {
            guard canOpenEntry(entry) else {
                refreshLockedEntryIDs()
                return false
            }

            refreshActiveLock()
            if forceReload {
                text = loadText(for: entry)
                hasUnsavedTextChanges = false
            }
            return true
        }

        guard canOpenEntry(entry) else {
            refreshLockedEntryIDs()
            return false
        }

        if savingCurrentEntry {
            flush()
        }

        let previousEntryID = selectedEntryID

        guard acquireLock(for: entry.id) else {
            refreshLockedEntryIDs()
            return false
        }

        if let previousEntryID, previousEntryID != entry.id {
            releaseLock(for: previousEntryID)
        }

        selectedEntryID = entry.id
        rememberSelectedEntryID(entry.id)
        text = loadText(for: entry)
        hasUnsavedTextChanges = false
        return true
    }

    private func rememberSelectedEntryID(_ id: NoteEntry.ID) {
        userDefaults.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
        ubiquitousStore.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
    }

    private func handleLockStoreChange(changedKeys: [String]?) {
        if let changedKeys,
           !changedKeys.contains(where: { $0.hasPrefix(Self.entryLockKeyPrefix) }) {
            return
        }

        refreshLockedEntryIDs()

        guard hasLoaded,
              let selectedEntryID,
              isLockedByOtherDevice(selectedEntryID) else {
            return
        }

        if let blankEntry = firstBlankEntry(in: entries),
           activateEntry(blankEntry, savingCurrentEntry: false) {
            return
        }

        createNewEntry(savingCurrentEntry: false)
    }

    private func refreshLockedEntryIDs() {
        guard storageMode == .iCloud else {
            lockedEntryIDs = []
            return
        }

        pruneExpiredLocks()

        lockedEntryIDs = Set(entries.map(\.id).filter(isLockedByOtherDevice))
    }

    private func acquireLock(for entryID: NoteEntry.ID) -> Bool {
        guard storageMode == .iCloud else {
            startLockHeartbeat(for: entryID)
            return true
        }

        guard !isLockedByOtherDevice(entryID) else {
            return false
        }

        writeLock(for: entryID)
        startLockHeartbeat(for: entryID)
        refreshLockedEntryIDs()
        return true
    }

    private func refreshActiveLock() {
        guard let activeLockEntryID,
              selectedEntryID == activeLockEntryID else {
            return
        }

        guard storageMode == .iCloud else {
            return
        }

        guard !isLockedByOtherDevice(activeLockEntryID) else {
            refreshLockedEntryIDs()
            return
        }

        writeLock(for: activeLockEntryID)
    }

    private func startLockHeartbeat(for entryID: NoteEntry.ID) {
        if activeLockEntryID == entryID {
            return
        }

        lockHeartbeatTask?.cancel()
        activeLockEntryID = entryID
        lockHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.lockHeartbeatInterval)

                guard !Task.isCancelled else {
                    return
                }

                self?.refreshActiveLock()
            }
        }
    }

    private func releaseActiveLock() {
        guard let activeLockEntryID else {
            return
        }

        releaseLock(for: activeLockEntryID)
    }

    private func releaseLock(for entryID: NoteEntry.ID) {
        if storageMode == .iCloud,
           lockRecord(for: entryID)?.deviceID == deviceID {
            ubiquitousStore.removeObject(forKey: lockKey(for: entryID))
        }

        if activeLockEntryID == entryID {
            lockHeartbeatTask?.cancel()
            lockHeartbeatTask = nil
            activeLockEntryID = nil
        }

        refreshLockedEntryIDs()
    }

    private func isLockedByOtherDevice(_ entryID: NoteEntry.ID) -> Bool {
        guard storageMode == .iCloud,
              let lock = lockRecord(for: entryID) else {
            return false
        }

        guard isActiveLock(lock) else {
            ubiquitousStore.removeObject(forKey: lockKey(for: entryID))
            return false
        }

        return lock.deviceID != deviceID
    }

    private func pruneExpiredLocks() {
        guard storageMode == .iCloud else {
            return
        }

        let lockEntries = ubiquitousStore.dictionaryRepresentation.filter { key, _ in
            key.hasPrefix(Self.entryLockKeyPrefix)
        }

        for (key, value) in lockEntries {
            guard let lock = lockRecord(from: value),
                  !isActiveLock(lock) else {
                continue
            }

            ubiquitousStore.removeObject(forKey: key)
        }

    }

    private func writeLock(for entryID: NoteEntry.ID) {
        let lock = EntryLock(
            entryID: entryID,
            deviceID: deviceID,
            refreshedAt: Date()
        )

        guard let encodedLock = try? JSONEncoder().encode(lock),
              let lockString = String(data: encodedLock, encoding: .utf8) else {
            return
        }

        ubiquitousStore.set(lockString, forKey: lockKey(for: entryID))
    }

    private func lockRecord(for entryID: NoteEntry.ID) -> EntryLock? {
        ubiquitousStore
            .string(forKey: lockKey(for: entryID))
            .flatMap(lockRecord(from:))
    }

    private func lockRecord(from value: Any) -> EntryLock? {
        guard let lockString = value as? String else {
            return nil
        }

        return lockRecord(from: lockString)
    }

    private func lockRecord(from lockString: String) -> EntryLock? {
        guard let data = lockString.data(using: .utf8) else {
            return nil
        }

        return try? JSONDecoder().decode(EntryLock.self, from: data)
    }

    private func isActiveLock(_ lock: EntryLock) -> Bool {
        Date().timeIntervalSince(lock.refreshedAt) < Self.lockLeaseDuration
    }

    private func lockKey(for entryID: NoteEntry.ID) -> String {
        Self.entryLockKeyPrefix + entryID.uuidString
    }

    private func isEmptyEntry(_ entry: NoteEntry) -> Bool {
        let url = url(for: entry)
        beginDownloadingUbiquitousItemIfNeeded(at: url)
        return isTextFileEmpty(at: url)
    }

    private func saveSelectedEntry(force: Bool = false) {
        guard force || hasUnsavedTextChanges else {
            return
        }

        guard let selectedEntryID,
              let index = entries.firstIndex(where: { $0.id == selectedEntryID }) else {
            return
        }

        let now = Date()
        let revision = textRevision
        let textToSave = text
        entries[index].updatedAt = now
        entries[index].preview = NoteEntry.preview(for: textToSave)
        entries[index].fileSize = Int64(textToSave.utf8.count)

        let primaryURL = url(for: entries[index])
        let mirrorURL = storageMode == .iCloud
            ? localDirectoryURL.appendingPathComponent(entries[index].fileName, isDirectory: false)
            : nil
        suppressDirectoryReloadForLocalMutation()
        enqueueDiskWrite(
            text: textToSave,
            primaryURL: primaryURL,
            mirrorURL: mirrorURL,
            revision: revision
        )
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
        guard hasLoaded,
              pendingSaveTask == nil,
              !isIgnoringDirectoryChangeFromLocalMutation() else {
            return
        }

        pendingReloadTask?.cancel()
        pendingReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled,
                  self?.pendingSaveTask == nil,
                  self?.isIgnoringDirectoryChangeFromLocalMutation() == false else {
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
        refreshLockedEntryIDs()

        guard !loadedEntries.isEmpty else {
            createNewEntry(savingCurrentEntry: false)
            return
        }

        let selectedEntry = selectedEntryID.flatMap { id in
            loadedEntries.first { $0.id == id && canOpenEntry($0) }
        } ?? startupBlankEntry(in: loadedEntries)

        guard let selectedEntry else {
            createNewEntry(savingCurrentEntry: false)
            return
        }

        if !activateEntry(selectedEntry, savingCurrentEntry: false, forceReload: true) {
            createNewEntry(savingCurrentEntry: false)
        }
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
        EntryFileIO.readText(at: url)
    }

    private func readTextPrefix(at url: URL, byteLimit: Int) -> String {
        EntryFileIO.readTextPrefix(at: url, byteLimit: byteLimit)
    }

    private func isTextFileEmpty(at url: URL) -> Bool {
        EntryFileIO.isTextFileEmpty(at: url, chunkSize: Self.emptyEntryReadChunkSize)
    }

    private func sortEntriesByUpdatedDate() {
        entries.sort { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }
    }

    private func removeEntryFile(_ entry: NoteEntry, from directoryURL: URL) {
        let url = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }

        do {
            suppressDirectoryReloadForLocalMutation()
            try fileManager.removeItem(at: url)
        } catch {
            assertionFailure("Could not delete note entry: \(error)")
        }
    }

    private func url(for entry: NoteEntry) -> URL {
        directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
    }

    private func enqueueDiskWrite(
        text: String,
        primaryURL: URL,
        mirrorURL: URL?,
        revision: Int
    ) {
        let previousWriteTask = pendingDiskWriteTask

        pendingDiskWriteTask = Task.detached(priority: .utility) { [weak self, previousWriteTask] in
            await previousWriteTask?.value

            guard !Task.isCancelled else {
                return
            }

            do {
                try EntryFileIO.writeText(text, to: primaryURL, mirrorURL: mirrorURL)
                await MainActor.run { [weak self] in
                    guard let self, self.textRevision == revision else {
                        return
                    }

                    self.hasUnsavedTextChanges = false
                }
            } catch {
                assertionFailure("Could not save note entry: \(error)")
            }
        }
    }

    private func suppressDirectoryReloadForLocalMutation() {
        ignoreDirectoryChangesUntil = Date().addingTimeInterval(Self.localMutationReloadSuppressionDuration)
    }

    private func isIgnoringDirectoryChangeFromLocalMutation() -> Bool {
        guard let ignoreDirectoryChangesUntil else {
            return false
        }

        if Date() < ignoreDirectoryChangesUntil {
            return true
        }

        self.ignoreDirectoryChangesUntil = nil
        return false
    }
}

private nonisolated enum StorageMode: Sendable {
    case iCloud
    case local
}

private nonisolated struct EntryLock: Codable, Sendable {
    let entryID: UUID
    let deviceID: String
    let refreshedAt: Date
}

private nonisolated struct StartupLoadResult: Sendable {
    let storageMode: StorageMode
    let directoryURL: URL
    let entries: [NoteEntry]
    let selectedEntryID: NoteEntry.ID?
    let selectedText: String?
    let didMigrateLocalEntriesToICloud: Bool
}

private nonisolated enum EntryFileIO {
    static func loadStartupEntries(
        localDirectoryURL: URL,
        iCloudContainerIdentifier: String,
        documentsDirectoryName: String,
        entriesDirectoryName: String,
        entryPreviewReadLimit: Int,
        didMigrateLocalEntriesToICloud: Bool,
        lastSelectedEntryID: NoteEntry.ID?
    ) -> StartupLoadResult {
        let fileManager = FileManager.default
        let cloudContainerURL = fileManager.url(forUbiquityContainerIdentifier: iCloudContainerIdentifier)
        let storageMode: StorageMode
        let directoryURL: URL

        if let cloudContainerURL {
            storageMode = .iCloud
            directoryURL = cloudContainerURL
                .appendingPathComponent(documentsDirectoryName, isDirectory: true)
                .appendingPathComponent(entriesDirectoryName, isDirectory: true)
        } else {
            storageMode = .local
            directoryURL = localDirectoryURL
        }

        try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)

        var didMigrate = false
        if storageMode == .iCloud, !didMigrateLocalEntriesToICloud {
            didMigrate = migrateLocalEntries(
                from: localDirectoryURL,
                to: directoryURL,
                fileManager: fileManager
            )
        }

        let entries = loadEntryMetadata(
            in: directoryURL,
            fileManager: fileManager,
            entryPreviewReadLimit: entryPreviewReadLimit
        )
        .sorted { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }

        let selectedEntry = startupSelectedEntry(in: entries, lastSelectedEntryID: lastSelectedEntryID)
        let selectedText = selectedEntry.map {
            readText(at: directoryURL.appendingPathComponent($0.fileName, isDirectory: false))
        }

        return StartupLoadResult(
            storageMode: storageMode,
            directoryURL: directoryURL,
            entries: entries,
            selectedEntryID: selectedEntry?.id,
            selectedText: selectedText,
            didMigrateLocalEntriesToICloud: didMigrate
        )
    }

    static func readText(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    static func readTextPrefix(at url: URL, byteLimit: Int) -> String {
        guard let fileHandle = try? FileHandle(forReadingFrom: url) else {
            return ""
        }

        defer {
            try? fileHandle.close()
        }

        let data = fileHandle.readData(ofLength: byteLimit)
        return String(decoding: data, as: UTF8.self)
    }

    static func isTextFileEmpty(at url: URL, chunkSize: Int) -> Bool {
        guard let fileHandle = try? FileHandle(forReadingFrom: url) else {
            return true
        }

        defer {
            try? fileHandle.close()
        }

        while true {
            let data = fileHandle.readData(ofLength: chunkSize)
            guard !data.isEmpty else {
                return true
            }

            let chunk = String(decoding: data, as: UTF8.self)
            if chunk.contains(where: { !$0.isWhitespace }) {
                return false
            }
        }
    }

    static func writeText(_ text: String, to primaryURL: URL, mirrorURL: URL?) throws {
        try text.write(to: primaryURL, atomically: true, encoding: .utf8)

        guard let mirrorURL else {
            return
        }

        try FileManager.default.createDirectory(
            at: mirrorURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: mirrorURL, atomically: true, encoding: .utf8)
    }

    private static func migrateLocalEntries(
        from localDirectoryURL: URL,
        to directoryURL: URL,
        fileManager: FileManager
    ) -> Bool {
        let localURLs = entryURLs(in: localDirectoryURL, fileManager: fileManager)

        for localURL in localURLs {
            let targetURL = directoryURL.appendingPathComponent(localURL.lastPathComponent, isDirectory: false)

            guard !fileManager.fileExists(atPath: targetURL.path) else {
                continue
            }

            try? fileManager.copyItem(at: localURL, to: targetURL)
        }

        return true
    }

    private static func loadEntryMetadata(
        in directoryURL: URL,
        fileManager: FileManager,
        entryPreviewReadLimit: Int
    ) -> [NoteEntry] {
        entryURLs(in: directoryURL, fileManager: fileManager).compactMap { url in
            let content = readTextPrefix(at: url, byteLimit: entryPreviewReadLimit)
            return NoteEntry.fromFile(url: url, content: content)
        }
    }

    private static func entryURLs(in directoryURL: URL, fileManager: FileManager) -> [URL] {
        ((try? fileManager.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? [])
        .filter { $0.pathExtension == NoteEntry.fileExtension }
    }

    private static func startupSelectedEntry(
        in entries: [NoteEntry],
        lastSelectedEntryID: NoteEntry.ID?
    ) -> NoteEntry? {
        if let lastSelectedEntryID,
           let lastSelectedEntry = entries.first(where: { $0.id == lastSelectedEntryID && $0.fileSize == 0 }) {
            return lastSelectedEntry
        }

        return entries.first { $0.fileSize == 0 }
    }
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
