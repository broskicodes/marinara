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
    @Published private(set) var isLoadingSelectedEntry = false
    @Published private(set) var selectionRequest: EditorSelectionRequest?

    private let localDirectoryURL: URL
    private var directoryURL: URL
    private let userDefaults: UserDefaults
    private let ubiquitousStore: NSUbiquitousKeyValueStore
    private let deviceID: String

    // Local files are the responsiveness and durability boundary. iCloud is an
    // eventually consistent mirror whose reads and writes never run on the UI actor.
    private var startupLoadTask: Task<Void, Never>?
    private var cloudSetupTask: Task<Void, Never>?
    private var cloudSnapshotLoadTask: Task<Void, Never>?
    private var pendingSaveTask: Task<Void, Never>?
    private var pendingReloadTask: Task<Void, Never>?
    private var reloadDiskTask: Task<Void, Never>?
    private var selectedEntryLoadTask: Task<Void, Never>?
    private var localDiskMutationTask: Task<Void, Never>?
    private var cloudDiskMutationTask: Task<Void, Never>?
    private var pendingCloudSyncTask: Task<Void, Never>?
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
    private var needsDiskReload = false
    private var pendingEntryLoad: EntryTextLoadRequest?
    private var activeEntryLoad: EntryTextLoadRequest?
    private var pendingSourceNavigation: EntryOrigin?
    private var pendingLocalMutations: [NoteEntry.ID: DiskMutationRequest] = [:]
    private var pendingCloudMutations: [NoteEntry.ID: DiskMutationRequest] = [:]
    private var activeLocalMutation: DiskMutationRequest?
    private var activeCloudMutation: DiskMutationRequest?
    private var shouldDrainCloudMutationsImmediately = false
    private var deletedEntryIDsDuringCloudSetup: Set<NoteEntry.ID> = []
    private var cloudEntriesAwaitingSnapshotUpload: Set<NoteEntry.ID> = []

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
    private static let localMutationReloadSuppressionDuration: TimeInterval = 3.0
    private static let cloudSyncDebounce: Duration = .seconds(4)
    private static let cloudSyncRetryDelay: Duration = .seconds(15)

    init(
        fileManager: FileManager = .default,
        userDefaults: UserDefaults = .standard,
        ubiquitousStore: NSUbiquitousKeyValueStore = .default
    ) {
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
        cloudSetupTask?.cancel()
        cloudSnapshotLoadTask?.cancel()
        pendingSaveTask?.cancel()
        pendingReloadTask?.cancel()
        reloadDiskTask?.cancel()
        selectedEntryLoadTask?.cancel()
        localDiskMutationTask?.cancel()
        cloudDiskMutationTask?.cancel()
        pendingCloudSyncTask?.cancel()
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
        let entryPreviewReadLimit = Self.entryPreviewReadLimit
        let lastSelectedEntryID = rememberedSelectedEntryID()

        startupLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = EntryFileIO.loadLocalStartupEntries(
                localDirectoryURL: localDirectoryURL,
                entryPreviewReadLimit: entryPreviewReadLimit,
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

        shouldDrainCloudMutationsImmediately = false

        if storageMode == .local {
            startCloudSetup()
        }

        if activeLockEntryID != nil {
            flush()
        }

        scheduleReloadFromExternalChange()
    }

    func prepareForScenePause() {
        // Keep the edit lock leased through transient inactive/background transitions.
        // If the app is really gone, the heartbeat stops and the lease expires.
        flush()
        flushPendingCloudMutations()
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
        pendingSourceNavigation = nil
        selectionRequest = nil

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
        pendingSourceNavigation = nil
        selectionRequest = nil
        _ = activateEntry(entry, savingCurrentEntry: savingCurrentEntry)
    }

    var selectedEntry: NoteEntry? {
        selectedEntryID.flatMap { id in
            entries.first { $0.id == id }
        }
    }

    var canMarinateCurrentEntry: Bool {
        selectedEntry != nil &&
            !isLoadingSelectedEntry &&
            text.contains(where: { !$0.isWhitespace })
    }

    func marinateSelection(_ selectedRange: NSRange) {
        guard let sourceEntry = selectedEntry,
              !isLoadingSelectedEntry,
              let origin = EntryOrigin.excerpt(
                sourceEntryID: sourceEntry.id,
                sourceText: text,
                selectedRange: selectedRange
              ) else {
            return
        }

        createDerivedEntry(origin: origin)
    }

    func marinateCurrentEntry() {
        guard let sourceEntry = selectedEntry,
              canMarinateCurrentEntry else {
            return
        }

        createDerivedEntry(origin: .fullEntry(
            sourceEntryID: sourceEntry.id,
            sourceText: text
        ))
    }

    func openSource(for origin: EntryOrigin) {
        guard let sourceEntry = entries.first(where: { $0.id == origin.sourceEntryID }) else {
            return
        }

        pendingSourceNavigation = origin
        selectionRequest = nil

        guard activateEntry(sourceEntry, savingCurrentEntry: true) else {
            pendingSourceNavigation = nil
            return
        }

        if !isLoadingSelectedEntry {
            finishSourceNavigationIfPossible()
        }
    }

    func consumeSelectionRequest(_ requestID: UUID) {
        guard selectionRequest?.id == requestID else {
            return
        }

        selectionRequest = nil
    }

    private func createDerivedEntry(origin: EntryOrigin) {
        flush()

        let newEntry = NoteEntry.create(origin: origin)
        let previousEntryID = selectedEntryID

        guard acquireLock(for: newEntry.id) else {
            return
        }

        if let previousEntryID, previousEntryID != newEntry.id {
            releaseLock(for: previousEntryID)
        }

        pendingSourceNavigation = nil
        selectionRequest = nil
        entries.insert(newEntry, at: 0)
        selectedEntryID = newEntry.id
        rememberSelectedEntryID(newEntry.id)
        text = ""
        hasUnsavedTextChanges = false
        textRevision += 1
        saveSelectedEntry(force: true)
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

        let localURL = localDirectoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
        enqueueLocalMutation(.delete(entryID: entry.id, url: localURL))

        if storageMode == .iCloud {
            suppressDirectoryReloadForLocalMutation()
            enqueueCloudMutation(.delete(entryID: entry.id, url: url(for: entry)))
        } else {
            deletedEntryIDsDuringCloudSetup.insert(entry.id)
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
        defer {
            startCloudSetup()
        }

        startupLoadTask = nil
        isLoading = false
        storageMode = result.storageMode
        directoryURL = result.directoryURL

        if result.didMigrateLocalEntriesToICloud {
            userDefaults.set(true, forKey: Self.didMigrateLocalEntriesToICloudKey)
        }

        entries = result.entries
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

    private func startCloudSetup() {
        guard cloudSetupTask == nil, storageMode == .local else {
            return
        }

        let localDirectoryURL = localDirectoryURL
        let iCloudContainerIdentifier = Self.iCloudContainerIdentifier
        let documentsDirectoryName = Self.documentsDirectoryName
        let entriesDirectoryName = Self.entriesDirectoryName
        let entryPreviewReadLimit = Self.entryPreviewReadLimit
        let didMigrateLocalEntriesToICloud = userDefaults.bool(forKey: Self.didMigrateLocalEntriesToICloudKey)
        let lastSelectedEntryID = rememberedSelectedEntryID()

        cloudSetupTask = Task.detached(priority: .utility) { [weak self] in
            let result = EntryFileIO.loadCloudStartupEntries(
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
                guard let self else {
                    return
                }

                self.cloudSetupTask = nil
                if let result {
                    self.applyCloudSetup(result)
                }
            }
        }
    }

    private func applyCloudSetup(_ result: StartupLoadResult) {
        guard result.storageMode == .iCloud else {
            return
        }

        storageMode = .iCloud
        directoryURL = result.directoryURL

        if result.didMigrateLocalEntriesToICloud {
            userDefaults.set(true, forKey: Self.didMigrateLocalEntriesToICloudKey)
        }

        let deletedEntryIDs = deletedEntryIDsDuringCloudSetup
        deletedEntryIDsDuringCloudSetup = []

        var mergedEntries = result.entries.filter { !deletedEntryIDs.contains($0.id) }
        var localEntriesToUpload: [NoteEntry] = []
        for var localEntry in entries {
            if let index = mergedEntries.firstIndex(where: { $0.id == localEntry.id }) {
                if localEntry.origin == nil {
                    localEntry.origin = mergedEntries[index].origin
                }
                if localEntry.updatedAt >= mergedEntries[index].updatedAt || localEntry.id == selectedEntryID {
                    mergedEntries[index] = localEntry
                    localEntriesToUpload.append(localEntry)
                }
            } else {
                mergedEntries.append(localEntry)
                localEntriesToUpload.append(localEntry)
            }
        }

        entries = mergedEntries.sorted { $0.updatedAt > $1.updatedAt }
        startObservingDirectory()

        if let activeLockEntryID {
            writeLock(for: activeLockEntryID)
        }
        refreshLockedEntryIDs()

        for deletedEntryID in deletedEntryIDs {
            guard let deletedEntry = result.entries.first(where: { $0.id == deletedEntryID }) else {
                continue
            }

            enqueueCloudMutation(.delete(
                entryID: deletedEntryID,
                url: directoryURL.appendingPathComponent(deletedEntry.fileName, isDirectory: false)
            ))
        }

        enqueueLocalSnapshotsForCloudUpload(localEntriesToUpload)
    }

    private func enqueueLocalSnapshotsForCloudUpload(_ localEntries: [NoteEntry]) {
        guard !localEntries.isEmpty else {
            return
        }

        var entriesToRead: [NoteEntry] = []
        for entry in localEntries {
            let pendingLocalText = pendingLocalMutations[entry.id]?.text ??
                (activeLocalMutation?.entryID == entry.id ? activeLocalMutation?.text : nil)
            let textToUpload: String?

            if selectedEntryID == entry.id {
                textToUpload = text
            } else {
                textToUpload = pendingLocalText
            }

            if let textToUpload {
                enqueueCloudMutation(.write(
                    entryID: entry.id,
                    text: textToUpload,
                    url: url(for: entry),
                    revision: textRevision,
                    origin: entry.origin
                ))
            } else {
                entriesToRead.append(entry)
            }
        }

        guard !entriesToRead.isEmpty else {
            return
        }

        cloudEntriesAwaitingSnapshotUpload.formUnion(entriesToRead.map(\.id))
        let localDirectoryURL = localDirectoryURL
        cloudSnapshotLoadTask?.cancel()
        cloudSnapshotLoadTask = Task.detached(priority: .utility) { [weak self] in
            let snapshots = EntryFileIO.loadLocalSnapshots(
                for: entriesToRead,
                in: localDirectoryURL
            )

            guard !Task.isCancelled else {
                return
            }

            await MainActor.run { [weak self] in
                guard let self else {
                    return
                }

                self.cloudSnapshotLoadTask = nil
                self.cloudEntriesAwaitingSnapshotUpload.subtract(entriesToRead.map(\.id))
                for snapshot in snapshots {
                    guard let entry = self.entries.first(where: { $0.id == snapshot.entryID }) else {
                        continue
                    }

                    let textToUpload = self.selectedEntryID == snapshot.entryID
                        ? self.text
                        : snapshot.text
                    self.enqueueCloudMutation(.write(
                        entryID: snapshot.entryID,
                        text: textToUpload,
                        url: self.url(for: entry),
                        revision: self.textRevision,
                        origin: entry.origin
                    ))
                }
            }
        }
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
           lastEntry.fileSize == 0,
           canOpenEntry(lastEntry) {
            return lastEntry
        }

        return firstBlankEntry(in: entries)
    }

    private func firstBlankEntry(in entries: [NoteEntry]) -> NoteEntry? {
        entries.first { canOpenEntry($0) && $0.fileSize == 0 && $0.origin == nil }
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
                beginLoadingText(for: entry)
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
        text = ""
        hasUnsavedTextChanges = false
        textRevision += 1
        beginLoadingText(for: entry)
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
        // Only zero/nonzero is used before the next metadata refresh. Avoid a
        // full UTF-8 traversal of a large entry on the UI actor.
        entries[index].fileSize = textToSave.isEmpty ? 0 : 1

        hasUnsavedTextChanges = true

        let localURL = localDirectoryURL.appendingPathComponent(entries[index].fileName, isDirectory: false)
        enqueueLocalMutation(.write(
            entryID: selectedEntryID,
            text: textToSave,
            url: localURL,
            revision: revision,
            origin: entries[index].origin
        ))

        if storageMode == .iCloud {
            suppressDirectoryReloadForLocalMutation()
            enqueueCloudMutation(.write(
                entryID: selectedEntryID,
                text: textToSave,
                url: url(for: entries[index]),
                revision: revision,
                origin: entries[index].origin
            ))
        }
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
        guard hasLoaded, !isLoading else {
            return
        }

        needsDiskReload = true
        pendingReloadTask?.cancel()
        pendingReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else {
                return
            }

            self?.pendingReloadTask = nil
            self?.beginReloadIfPossible()
        }
    }

    private func beginReloadIfPossible() {
        guard needsDiskReload, reloadDiskTask == nil else {
            return
        }

        guard pendingSaveTask == nil,
              !hasUnsavedTextChanges,
              !isIgnoringDirectoryChangeFromLocalMutation() else {
            scheduleReloadRetry()
            return
        }

        needsDiskReload = false

        let directoryURL = directoryURL
        let localDirectoryURL = localDirectoryURL
        let storageMode = storageMode
        let selectedEntryID = selectedEntryID
        let revision = textRevision
        let entryPreviewReadLimit = Self.entryPreviewReadLimit

        reloadDiskTask = Task.detached(priority: .utility) { [weak self] in
            let result = EntryFileIO.loadReloadEntries(
                directoryURL: directoryURL,
                localDirectoryURL: localDirectoryURL,
                storageMode: storageMode,
                selectedEntryID: selectedEntryID,
                entryPreviewReadLimit: entryPreviewReadLimit
            )

            guard !Task.isCancelled else {
                return
            }

            await MainActor.run { [weak self] in
                self?.applyReload(
                    result,
                    directoryURL: directoryURL,
                    expectedRevision: revision
                )
            }
        }
    }

    private func scheduleReloadRetry() {
        guard pendingReloadTask == nil else {
            return
        }

        pendingReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else {
                return
            }

            self?.pendingReloadTask = nil
            self?.beginReloadIfPossible()
        }
    }

    private func applyReload(
        _ result: ReloadLoadResult,
        directoryURL: URL,
        expectedRevision: Int
    ) {
        reloadDiskTask = nil

        defer {
            if needsDiskReload {
                scheduleReloadRetry()
            }
        }

        guard self.directoryURL == directoryURL,
              textRevision == expectedRevision,
              pendingSaveTask == nil,
              !hasUnsavedTextChanges else {
            needsDiskReload = true
            return
        }

        var loadedEntries = result.entries

        if storageMode == .iCloud {
            for localEntry in entries where hasPendingCloudWrite(for: localEntry.id) {
                if let index = loadedEntries.firstIndex(where: { $0.id == localEntry.id }) {
                    loadedEntries[index] = localEntry
                } else {
                    loadedEntries.append(localEntry)
                }
            }
        }

        loadedEntries.sort { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }

        entries = loadedEntries
        refreshLockedEntryIDs()

        guard !loadedEntries.isEmpty else {
            createNewEntry(savingCurrentEntry: false)
            return
        }

        let selectedEntry = self.selectedEntryID.flatMap { id in
            loadedEntries.first { $0.id == id && canOpenEntry($0) }
        } ?? startupBlankEntry(in: loadedEntries)

        guard let selectedEntry else {
            createNewEntry(savingCurrentEntry: false)
            return
        }

        if selectedEntry.id == self.selectedEntryID {
            if result.selectedEntryID == selectedEntry.id,
               let selectedText = result.selectedText,
               !hasPendingCloudWrite(for: selectedEntry.id),
               text != selectedText {
                text = selectedText
                hasUnsavedTextChanges = false
                textRevision += 1

                if storageMode == .iCloud {
                    let localURL = localDirectoryURL.appendingPathComponent(
                        selectedEntry.fileName,
                        isDirectory: false
                    )
                    enqueueLocalMutation(.write(
                        entryID: selectedEntry.id,
                        text: selectedText,
                        url: localURL,
                        revision: textRevision,
                        origin: selectedEntry.origin,
                        modificationDate: selectedEntry.updatedAt
                    ))
                }
            }
            return
        }

        if !activateEntry(selectedEntry, savingCurrentEntry: false) {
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

    private func sortEntriesByUpdatedDate() {
        entries.sort { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }
    }

    private func url(for entry: NoteEntry) -> URL {
        directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
    }

    private func beginLoadingText(for entry: NoteEntry) {
        let request = EntryTextLoadRequest(
            entryID: entry.id,
            cloudURL: storageMode == .iCloud ? url(for: entry) : nil,
            localURL: localDirectoryURL.appendingPathComponent(entry.fileName, isDirectory: false),
            modificationDate: entry.updatedAt,
            expectedRevision: textRevision
        )

        pendingEntryLoad = request
        isLoadingSelectedEntry = true
        startNextEntryLoadIfNeeded()
    }

    private func startNextEntryLoadIfNeeded() {
        guard activeEntryLoad == nil, let request = pendingEntryLoad else {
            return
        }

        pendingEntryLoad = nil
        activeEntryLoad = request
        selectedEntryLoadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let loadedText = EntryFileIO.loadEntryText(request)

            guard !Task.isCancelled else {
                return
            }

            await MainActor.run { [weak self] in
                self?.finishEntryLoad(request, loadedText: loadedText)
            }
        }
    }

    private func finishEntryLoad(_ request: EntryTextLoadRequest, loadedText: String?) {
        activeEntryLoad = nil
        selectedEntryLoadTask = nil

        if selectedEntryID == request.entryID,
           textRevision == request.expectedRevision,
           !hasUnsavedTextChanges,
           let loadedText {
            text = loadedText
            textRevision += 1
        }

        startNextEntryLoadIfNeeded()
        isLoadingSelectedEntry = activeEntryLoad?.entryID == selectedEntryID ||
            pendingEntryLoad?.entryID == selectedEntryID

        if !isLoadingSelectedEntry {
            finishSourceNavigationIfPossible()
        }

        if request.cloudURL != nil {
            scheduleReloadFromExternalChange()
        }
    }

    private func finishSourceNavigationIfPossible() {
        guard let origin = pendingSourceNavigation,
              selectedEntryID == origin.sourceEntryID,
              !isLoadingSelectedEntry else {
            return
        }

        pendingSourceNavigation = nil
        selectionRequest = EditorSelectionRequest(range: origin.selectionRange(in: text))
    }

    private func enqueueLocalMutation(_ mutation: DiskMutationRequest) {
        pendingLocalMutations[mutation.entryID] = mutation
        startNextLocalMutationIfNeeded()
    }

    private func startNextLocalMutationIfNeeded() {
        guard activeLocalMutation == nil,
              let entryID = pendingLocalMutations.keys.first,
              let mutation = pendingLocalMutations.removeValue(forKey: entryID) else {
            return
        }

        activeLocalMutation = mutation
        localDiskMutationTask = Task.detached(priority: .utility) { [weak self] in
            let errorDescription = EntryFileIO.perform(mutation)

            await MainActor.run { [weak self] in
                self?.finishLocalMutation(mutation, errorDescription: errorDescription)
            }
        }
    }

    private func finishLocalMutation(_ mutation: DiskMutationRequest, errorDescription: String?) {
        activeLocalMutation = nil
        localDiskMutationTask = nil

        if let errorDescription {
            NSLog("Marinara local file operation failed: %@", errorDescription)
        } else if let revision = mutation.revision,
                  selectedEntryID == mutation.entryID,
                  textRevision == revision {
            hasUnsavedTextChanges = false
        }

        startNextLocalMutationIfNeeded()
    }

    private func enqueueCloudMutation(_ mutation: DiskMutationRequest) {
        pendingCloudMutations[mutation.entryID] = mutation
        scheduleCloudSync()
    }

    private func scheduleCloudSync() {
        scheduleCloudSync(after: Self.cloudSyncDebounce)
    }

    private func scheduleCloudSync(after delay: Duration) {
        guard !shouldDrainCloudMutationsImmediately else {
            startNextCloudMutationIfNeeded()
            return
        }

        pendingCloudSyncTask?.cancel()
        pendingCloudSyncTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else {
                return
            }

            self?.pendingCloudSyncTask = nil
            self?.shouldDrainCloudMutationsImmediately = true
            self?.startNextCloudMutationIfNeeded()
        }
    }

    private func flushPendingCloudMutations() {
        pendingCloudSyncTask?.cancel()
        pendingCloudSyncTask = nil
        shouldDrainCloudMutationsImmediately = true
        startNextCloudMutationIfNeeded()
    }

    private func startNextCloudMutationIfNeeded() {
        guard activeCloudMutation == nil,
              let entryID = pendingCloudMutations.keys.first,
              let mutation = pendingCloudMutations.removeValue(forKey: entryID) else {
            return
        }

        activeCloudMutation = mutation
        cloudDiskMutationTask = Task.detached(priority: .utility) { [weak self] in
            let errorDescription = EntryFileIO.perform(mutation)

            await MainActor.run { [weak self] in
                self?.finishCloudMutation(mutation, errorDescription: errorDescription)
            }
        }
    }

    private func finishCloudMutation(_ mutation: DiskMutationRequest, errorDescription: String?) {
        activeCloudMutation = nil
        cloudDiskMutationTask = nil

        if let errorDescription {
            NSLog("Marinara iCloud file operation failed: %@", errorDescription)
            if pendingCloudMutations[mutation.entryID] == nil {
                pendingCloudMutations[mutation.entryID] = mutation
            }
            shouldDrainCloudMutationsImmediately = false
            scheduleCloudSync(after: Self.cloudSyncRetryDelay)
            return
        }

        if shouldDrainCloudMutationsImmediately {
            startNextCloudMutationIfNeeded()
            if activeCloudMutation == nil, pendingCloudMutations.isEmpty {
                shouldDrainCloudMutationsImmediately = false
            }
        } else if !pendingCloudMutations.isEmpty {
            scheduleCloudSync()
        }
    }

    private func hasPendingCloudWrite(for entryID: NoteEntry.ID) -> Bool {
        activeCloudMutation?.entryID == entryID && activeCloudMutation?.revision != nil ||
            pendingCloudMutations[entryID]?.revision != nil ||
            cloudEntriesAwaitingSnapshotUpload.contains(entryID)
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

private nonisolated struct ReloadLoadResult: Sendable {
    let entries: [NoteEntry]
    let selectedEntryID: NoteEntry.ID?
    let selectedText: String?
}

private nonisolated struct EntryTextLoadRequest: Sendable {
    let entryID: NoteEntry.ID
    let cloudURL: URL?
    let localURL: URL
    let modificationDate: Date
    let expectedRevision: Int
}

private nonisolated struct LocalEntrySnapshot: Sendable {
    let entryID: NoteEntry.ID
    let text: String
}

private nonisolated struct DiskMutationRequest: Sendable {
    let entryID: NoteEntry.ID
    let text: String?
    let url: URL
    let revision: Int?
    let origin: EntryOrigin?
    let modificationDate: Date?

    static func write(
        entryID: NoteEntry.ID,
        text: String,
        url: URL,
        revision: Int,
        origin: EntryOrigin?,
        modificationDate: Date? = nil
    ) -> DiskMutationRequest {
        DiskMutationRequest(
            entryID: entryID,
            text: text,
            url: url,
            revision: revision,
            origin: origin,
            modificationDate: modificationDate
        )
    }

    static func delete(entryID: NoteEntry.ID, url: URL) -> DiskMutationRequest {
        DiskMutationRequest(
            entryID: entryID,
            text: nil,
            url: url,
            revision: nil,
            origin: nil,
            modificationDate: nil
        )
    }
}

private nonisolated struct EntryFileMetadata: Codable, Sendable {
    let schemaVersion: Int
    let origin: EntryOrigin

    init(origin: EntryOrigin) {
        self.schemaVersion = 1
        self.origin = origin
    }
}

private nonisolated enum EntryFileIO {
    static func loadLocalStartupEntries(
        localDirectoryURL: URL,
        entryPreviewReadLimit: Int,
        lastSelectedEntryID: NoteEntry.ID?
    ) -> StartupLoadResult {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: localDirectoryURL, withIntermediateDirectories: true)

        let entries = loadEntryMetadata(
            in: localDirectoryURL,
            localDirectoryURL: localDirectoryURL,
            fileManager: fileManager,
            storageMode: .local,
            entryPreviewReadLimit: entryPreviewReadLimit
        )
        .sorted { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }

        let selectedEntry = startupSelectedEntry(in: entries, lastSelectedEntryID: lastSelectedEntryID)
        let selectedText = selectedEntry.flatMap { entry in
            readTextIfAvailable(
                at: localDirectoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            )
        }

        return StartupLoadResult(
            storageMode: .local,
            directoryURL: localDirectoryURL,
            entries: entries,
            selectedEntryID: selectedEntry?.id,
            selectedText: selectedText,
            didMigrateLocalEntriesToICloud: false
        )
    }

    static func loadCloudStartupEntries(
        localDirectoryURL: URL,
        iCloudContainerIdentifier: String,
        documentsDirectoryName: String,
        entriesDirectoryName: String,
        entryPreviewReadLimit: Int,
        didMigrateLocalEntriesToICloud: Bool,
        lastSelectedEntryID: NoteEntry.ID?
    ) -> StartupLoadResult? {
        let fileManager = FileManager.default
        guard let cloudContainerURL = fileManager.url(
            forUbiquityContainerIdentifier: iCloudContainerIdentifier
        ) else {
            return nil
        }

        let storageMode = StorageMode.iCloud
        let directoryURL = cloudContainerURL
            .appendingPathComponent(documentsDirectoryName, isDirectory: true)
            .appendingPathComponent(entriesDirectoryName, isDirectory: true)

        try? fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: localDirectoryURL, withIntermediateDirectories: true)

        let didFindLocalEntries = migrateLocalEntries(
            from: localDirectoryURL,
            to: directoryURL,
            fileManager: fileManager
        )
        let didMigrate = !didMigrateLocalEntriesToICloud && didFindLocalEntries

        let entries = loadEntryMetadata(
            in: directoryURL,
            localDirectoryURL: localDirectoryURL,
            fileManager: fileManager,
            storageMode: storageMode,
            entryPreviewReadLimit: entryPreviewReadLimit
        )
        .sorted { lhs, rhs in
            lhs.updatedAt > rhs.updatedAt
        }

        let selectedEntry = startupSelectedEntry(in: entries, lastSelectedEntryID: lastSelectedEntryID)

        return StartupLoadResult(
            storageMode: storageMode,
            directoryURL: directoryURL,
            entries: entries,
            selectedEntryID: selectedEntry?.id,
            selectedText: nil,
            didMigrateLocalEntriesToICloud: didMigrate
        )
    }

    static func loadReloadEntries(
        directoryURL: URL,
        localDirectoryURL: URL,
        storageMode: StorageMode,
        selectedEntryID: NoteEntry.ID?,
        entryPreviewReadLimit: Int
    ) -> ReloadLoadResult {
        let fileManager = FileManager.default
        let entries = loadEntryMetadata(
            in: directoryURL,
            localDirectoryURL: localDirectoryURL,
            fileManager: fileManager,
            storageMode: storageMode,
            entryPreviewReadLimit: entryPreviewReadLimit
        )

        let selectedEntry = selectedEntryID.flatMap { id in
            entries.first { $0.id == id }
        }
        let selectedText = selectedEntry.flatMap { entry -> String? in
            let selectedURL = directoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            startDownloadingIfNeeded(selectedURL, storageMode: storageMode, fileManager: fileManager)

            guard let text = readTextIfAvailable(at: selectedURL) else {
                return nil
            }

            return text
        }

        return ReloadLoadResult(
            entries: entries,
            selectedEntryID: selectedEntry?.id,
            selectedText: selectedText
        )
    }

    static func loadEntryText(_ request: EntryTextLoadRequest) -> String? {
        if let localText = readTextIfAvailable(at: request.localURL) {
            return localText
        }

        guard let cloudURL = request.cloudURL else {
            return nil
        }

        let fileManager = FileManager.default
        try? fileManager.startDownloadingUbiquitousItem(at: cloudURL)

        guard let cloudText = readTextIfAvailable(at: cloudURL) else {
            return nil
        }

        try? writeText(cloudText, to: request.localURL)
        try? fileManager.setAttributes(
            [.modificationDate: request.modificationDate],
            ofItemAtPath: request.localURL.path
        )
        return cloudText
    }

    static func loadLocalSnapshots(
        for entries: [NoteEntry],
        in localDirectoryURL: URL
    ) -> [LocalEntrySnapshot] {
        entries.compactMap { entry in
            let url = localDirectoryURL.appendingPathComponent(entry.fileName, isDirectory: false)
            guard let text = readTextIfAvailable(at: url) else {
                return nil
            }

            return LocalEntrySnapshot(entryID: entry.id, text: text)
        }
    }

    static func perform(_ mutation: DiskMutationRequest) -> String? {
        do {
            if let text = mutation.text {
                try writeText(text, to: mutation.url)
                if let origin = mutation.origin {
                    try writeMetadata(
                        EntryFileMetadata(origin: origin),
                        to: metadataURL(for: mutation.url)
                    )
                }
                if let modificationDate = mutation.modificationDate {
                    try FileManager.default.setAttributes(
                        [.modificationDate: modificationDate],
                        ofItemAtPath: mutation.url.path
                    )
                }
            } else {
                let metadataURL = metadataURL(for: mutation.url)
                if FileManager.default.fileExists(atPath: mutation.url.path) {
                    try FileManager.default.removeItem(at: mutation.url)
                }
                if FileManager.default.fileExists(atPath: metadataURL.path) {
                    try FileManager.default.removeItem(at: metadataURL)
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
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

    private static func readTextIfAvailable(at url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    private static func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func writeMetadata(_ metadata: EntryFileMetadata, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(metadata)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    private static func migrateLocalEntries(
        from localDirectoryURL: URL,
        to directoryURL: URL,
        fileManager: FileManager
    ) -> Bool {
        let localURLs = entryURLs(in: localDirectoryURL, fileManager: fileManager)

        for localURL in localURLs {
            let targetURL = directoryURL.appendingPathComponent(localURL.lastPathComponent, isDirectory: false)
            if !fileManager.fileExists(atPath: targetURL.path) {
                try? fileManager.copyItem(at: localURL, to: targetURL)
            }

            let localMetadataURL = metadataURL(for: localURL)
            let targetMetadataURL = metadataURL(for: targetURL)
            if fileManager.fileExists(atPath: localMetadataURL.path),
               !fileManager.fileExists(atPath: targetMetadataURL.path) {
                try? fileManager.copyItem(at: localMetadataURL, to: targetMetadataURL)
            }
        }

        return !localURLs.isEmpty
    }

    private static func loadEntryMetadata(
        in directoryURL: URL,
        localDirectoryURL: URL,
        fileManager: FileManager,
        storageMode: StorageMode,
        entryPreviewReadLimit: Int
    ) -> [NoteEntry] {
        entryURLs(in: directoryURL, fileManager: fileManager).compactMap { url in
            startDownloadingIfNeeded(url, storageMode: storageMode, fileManager: fileManager)
            let content = readTextPrefix(at: url, byteLimit: entryPreviewReadLimit)
            let origin = loadOrigin(
                for: url,
                localDirectoryURL: localDirectoryURL,
                storageMode: storageMode,
                fileManager: fileManager
            )
            return NoteEntry.fromFile(url: url, content: content, origin: origin)
        }
    }

    private static func loadOrigin(
        for entryURL: URL,
        localDirectoryURL: URL,
        storageMode: StorageMode,
        fileManager: FileManager
    ) -> EntryOrigin? {
        let primaryMetadataURL = metadataURL(for: entryURL)
        startDownloadingIfNeeded(primaryMetadataURL, storageMode: storageMode, fileManager: fileManager)

        if let metadata = readMetadata(at: primaryMetadataURL) {
            if storageMode == .iCloud {
                let localMetadataURL = localDirectoryURL.appendingPathComponent(
                    primaryMetadataURL.lastPathComponent,
                    isDirectory: false
                )
                try? writeMetadata(metadata, to: localMetadataURL)
            }
            return metadata.origin
        }

        guard storageMode == .iCloud else {
            return nil
        }

        let localMetadataURL = localDirectoryURL.appendingPathComponent(
            primaryMetadataURL.lastPathComponent,
            isDirectory: false
        )
        return readMetadata(at: localMetadataURL)?.origin
    }

    private static func readMetadata(at url: URL) -> EntryFileMetadata? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }

        return try? JSONDecoder().decode(EntryFileMetadata.self, from: data)
    }

    private static func metadataURL(for entryURL: URL) -> URL {
        entryURL
            .deletingPathExtension()
            .appendingPathExtension("meta.json")
    }

    private static func startDownloadingIfNeeded(
        _ url: URL,
        storageMode: StorageMode,
        fileManager: FileManager
    ) {
        guard storageMode == .iCloud else {
            return
        }

        try? fileManager.startDownloadingUbiquitousItem(at: url)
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

        return entries.first { $0.fileSize == 0 && $0.origin == nil } ??
            entries.first { $0.fileSize == 0 }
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
