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
    private var pendingSaveTask: Task<Void, Never>?
    private var pendingReloadTask: Task<Void, Never>?
    private var lockHeartbeatTask: Task<Void, Never>?
    private var directoryPresenter: EntryDirectoryPresenter?
    private var lockObserver: NSObjectProtocol?
    private var storageMode: StorageMode = .local
    private var activeLockEntryID: NoteEntry.ID?
    private var hasLoaded = false

    private static let lastSelectedEntryIDKey = "lastSelectedEntryID"
    private static let didMigrateLocalEntriesToICloudKey = "didMigrateLocalEntriesToICloud"
    private static let deviceIDKey = "deviceID"
    private static let entryLockKeyPrefix = "entryLock."
    private static let iCloudContainerIdentifier = "iCloud.dev.brhall.marinara"
    private static let entriesDirectoryName = "Marinara"
    private static let documentsDirectoryName = "Documents"
    private static let lockLeaseDuration: TimeInterval = 45
    private static let lockHeartbeatInterval: Duration = .seconds(15)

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
        ubiquitousStore.synchronize()
        configureStorage()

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

        if let blankEntry = startupBlankEntry(in: loadedEntries) {
            selectEntry(blankEntry, savingCurrentEntry: false)
        } else {
            createNewEntry(savingCurrentEntry: false)
        }
    }

    func refreshFromDisk() {
        guard hasLoaded else {
            return
        }

        if activeLockEntryID != nil {
            flush()
        }

        configureStorage()
        reloadEntriesPreservingSelection()
    }

    func deactivate() {
        flush()
        releaseActiveLock()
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

        if let blankEntry = firstBlankEntry(in: entries),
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
        saveSelectedEntry()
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

        return entries.first { $0.id == id && canOpenEntry($0) }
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
        return true
    }

    private func rememberSelectedEntryID(_ id: NoteEntry.ID) {
        userDefaults.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
        ubiquitousStore.set(id.uuidString, forKey: Self.lastSelectedEntryIDKey)
        ubiquitousStore.synchronize()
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

        ubiquitousStore.synchronize()
        pruneExpiredLocks()

        lockedEntryIDs = Set(entries.map(\.id).filter(isLockedByOtherDevice))
    }

    private func acquireLock(for entryID: NoteEntry.ID) -> Bool {
        guard storageMode == .iCloud else {
            startLockHeartbeat(for: entryID)
            return true
        }

        ubiquitousStore.synchronize()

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
            ubiquitousStore.synchronize()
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
            ubiquitousStore.synchronize()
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

        ubiquitousStore.synchronize()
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
        ubiquitousStore.synchronize()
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

    private func removeEntryFile(_ entry: NoteEntry, from directoryURL: URL) {
        let url = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            return
        }

        do {
            try fileManager.removeItem(at: url)
        } catch {
            assertionFailure("Could not delete note entry: \(error)")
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

private struct EntryLock: Codable {
    let entryID: UUID
    let deviceID: String
    let refreshedAt: Date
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
