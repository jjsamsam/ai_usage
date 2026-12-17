import SwiftUI
import UniformTypeIdentifiers
import WidgetKit

@MainActor
final class UsageModel: ObservableObject {
    @Published private(set) var state: UsageState = .init()
    @Published private(set) var storageIssue: String?
    @Published private(set) var connectionName: String?
    @Published private(set) var connectionMessage: String?
    @Published private(set) var lastFileRead: Date?
    @Published private(set) var reading = false
    @Published private(set) var refreshing = false
    @Published private(set) var refreshIOBusy = false
    @Published private(set) var refreshMessage: String?

    private struct PendingRefresh: Codable, Sendable {
        let request: UsageRefreshRequest
        var sent: Bool
    }

    private let defaults = UserDefaults.standard
    private let bookmarkKey = "usage-file-bookmark-v1"
    private let nameKey = "usage-file-name-v1"
    private let fileReadKey = "usage-file-success-at-v1"
    private let geminiMigrationKey = "local.jongho.aiusage.store-migration.built-in-gemini-v1"
    private var dataURL: URL?
    private var readTask: Task<Void, Never>?
    private let pendingKey = "usage-file-pending-refresh-v1"
    private var pendingRefresh: PendingRefresh?
    private var refreshTask: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var refreshToken: UUID?
    private var refreshProgress: UsageRefreshProgress = .waitingForMac
    private var active = false

    init() {
        do {
            let url = try UsageDisk.sharedURL()
            state = try UsageDisk.load(from: url)
            dataURL = url
            try completeGeminiMigration()
        } catch { storageIssue = error.localizedDescription }
        connectionName = defaults.string(forKey: nameKey)
        lastFileRead = defaults.object(forKey: fileReadKey) as? Date
        if defaults.data(forKey: bookmarkKey) != nil,
           let saved = defaults.data(forKey: pendingKey),
           let pending = try? JSONDecoder().decode(PendingRefresh.self, from: saved),
           pending.request.time != nil {
            pendingRefresh = pending
            refreshing = true
            refreshMessage = "Waiting for your Mac to respond."
        }
    }

    private func completeGeminiMigration() throws {
        guard !defaults.bool(forKey: geminiMigrationKey) else { return }
        var migrated = state
        if migrated.appendBuiltInGeminiIfEligible() { try persist(migrated) }
        // A failed save is retried next launch; user removal after a completed migration stays removed.
        defaults.set(true, forKey: geminiMigrationKey)
    }

    private func persist(_ next: UsageState) throws {
        guard let dataURL else { throw UsageError.sharedStorageUnavailable }
        try UsageDisk.save(next, to: dataURL)
        state = next
        WidgetCenter.shared.reloadTimelines(ofKind: UsageDisk.widgetKind)
    }

    func save(_ target: UsageTarget) throws {
        var next = state
        try next.saveTarget(target)
        try persist(next)
    }

    func remove(_ targets: IndexSet) throws {
        var next = state
        next.removeTargets(targets)
        try persist(next)
    }

    func move(_ source: IndexSet, to position: Int) throws {
        var next = state
        next.targets.move(fromOffsets: source, toOffset: position)
        try persist(next)
    }

    func record(_ drafts: [ObservationDraft], now: Date) throws {
        var next = state
        _ = try next.insert(drafts, origin: .manual, now: now)
        try persist(next)
    }

    func importOnce(_ url: URL) {
        guard !refreshing else { return }
        replaceQueuedRead()
        beginRead(selecting: url, saveBookmark: false, manualImport: true)
    }

    func connect(_ url: URL) {
        guard !refreshing else { return }
        replaceQueuedRead()
        refreshMessage = nil
        beginRead(selecting: url, saveBookmark: true, manualImport: false)
    }

    private func replaceQueuedRead() {
        readTask?.cancel()
        readTask = nil
        reading = false
    }

    func setForeground(_ foreground: Bool) {
        active = foreground
        guard foreground, let bookmark = defaults.data(forKey: bookmarkKey) else { return }
        if pendingRefresh != nil {
            beginRefresh(bookmark)
        } else if refreshTask == nil {
            beginRead(bookmark: bookmark)
        }
    }

    /// The button and pull-to-refresh both enter through here. Opening the app only reads/resumes.
    func requestRefresh() {
        guard let bookmark = defaults.data(forKey: bookmarkKey) else {
            refreshMessage = "Connect a folder or file first."
            return
        }
        guard active, !refreshing else { return }
        guard refreshTask == nil else {
            refreshMessage = "The last file operation is still finishing. Try Refresh again when it’s done."
            return
        }
        replaceQueuedRead()
        refreshProgress = .waitingForMac
        savePending(.init(request: .init(now: Date()), sent: false))
        refreshMessage = "Requesting fresh usage from your Mac."
        beginRefresh(bookmark)
    }

    func disconnect() {
        replaceQueuedRead()
        refreshTask?.cancel()
        refreshTask = nil
        refreshToken = nil
        refreshIOBusy = false
        deadlineTask?.cancel()
        deadlineTask = nil
        savePending(nil)
        for key in [bookmarkKey, nameKey, fileReadKey] { defaults.removeObject(forKey: key) }
        connectionName = nil
        connectionMessage = nil
        refreshMessage = nil
        lastFileRead = nil
    }

    private func savePending(_ value: PendingRefresh?) {
        pendingRefresh = value
        refreshing = value != nil
        if let value, let encoded = try? JSONEncoder().encode(value) {
            defaults.set(encoded, forKey: pendingKey)
        } else {
            defaults.removeObject(forKey: pendingKey)
        }
    }

    private func finishRefresh(_ message: String?) {
        deadlineTask?.cancel()
        deadlineTask = nil
        savePending(nil)
        refreshMessage = message
    }

    private func finishTimedOutRefresh() {
        let message = pendingRefresh?.sent == true
            ? refreshProgress.timeoutMessage
            : "Couldn’t confirm the request was sent. Showing saved readings."
        finishRefresh(message)
    }

    private func beginRefresh(_ bookmark: Data) {
        guard active, refreshTask == nil, let pending = pendingRefresh,
              let sentAt = pending.request.time else { return }
        let deadline = sentAt.addingTimeInterval(UsageRefreshRequest.maxWait)
        let now = Date()
        guard deadline > now, sentAt <= now else {
            finishTimedOutRefresh()
            beginRead(bookmark: bookmark)
            return
        }
        let token = UUID()
        refreshToken = token
        refreshIOBusy = true
        // The visible timeout does not wait on a stalled Files provider. The worker keeps its slot
        // until any in-flight coordinated I/O returns, so a second request cannot overlap it.
        deadlineTask?.cancel()
        deadlineTask = Task {
            try? await Task.sleep(for: .seconds(deadline.timeIntervalSince(now)))
            guard !Task.isCancelled, self.refreshToken == token, self.pendingRefresh != nil else { return }
            self.finishTimedOutRefresh()
        }
        refreshTask = Task {
            defer {
                if self.refreshToken == token {
                    self.refreshTask = nil
                    self.refreshToken = nil
                    self.refreshIOBusy = false
                    self.deadlineTask?.cancel()
                    self.deadlineTask = nil
                    if self.pendingRefresh != nil && self.active { self.beginRefresh(bookmark) }
                }
            }

            @MainActor func current() -> Bool {
                !Task.isCancelled && self.refreshToken == token && self.pendingRefresh?.request == pending.request
                    && Date() < deadline
            }

            if !pending.sent {
                do {
                    let isFolder = try await Task.detached(priority: .userInitiated) {
                        try UsageImportFile.sendRequest(pending.request, to: bookmark, before: deadline)
                    }.value
                    guard current() else { return }
                    if !isFolder {
                        self.finishRefresh("Reading the file again. Connect a folder to request fresh usage from your Mac.")
                        self.beginRead(bookmark: bookmark)
                        return
                    }
                    self.savePending(.init(request: pending.request, sent: true))
                    self.refreshMessage = "Waiting for your Mac to respond."
                } catch {
                    guard current() else { return }
                    self.finishRefresh("Couldn’t send the request to your Mac. Reading the connected file again.")
                    self.beginRead(bookmark: bookmark)
                    return
                }
            }

            var response: UsageRefreshReceipt?
            var freshObservations: [ObservationDraft] = []
            while current() && self.active {
                let read = await Task.detached(priority: .utility) {
                    UsageImportFile.poll(bookmark: bookmark)
                }.value
                guard current(), self.active else { return }
                let readAt = Date()
                if let receipt = read.receipt, receipt.matches(pending.request, now: readAt) {
                    response = receipt
                }
                if let file = read.file, let accepted = try? self.apply(file, manualImport: false, now: readAt),
                   accepted.rows.contains(where: { $0.observedAt >= sentAt }) {
                    freshObservations = accepted.rows.filter { $0.observedAt >= sentAt }
                }
                let progress = UsageRefreshProgress.assess(
                    request: pending.request, receipt: response, accepted: freshObservations, now: readAt
                )
                self.refreshProgress = progress
                switch progress {
                case .waitingForMac:
                    self.refreshMessage = "Waiting for your Mac to respond."
                case .waitingForMacWithReadings:
                    self.refreshMessage = "New readings arrived. Waiting for your Mac to confirm the refresh."
                case .waitingForFile:
                    self.refreshMessage = "Your Mac responded. Waiting for the updated usage file."
                case .updated:
                    self.finishRefresh("Updated with fresh readings from your Mac.")
                    return
                case .partial:
                    self.finishRefresh("Updated the readings your Mac could check. Showing the previous values for the rest.")
                    return
                case .noFreshData:
                    self.finishRefresh("Your Mac responded but didn’t find any new readings.")
                    return
                }
                let delay = min(3, deadline.timeIntervalSinceNow)
                guard delay > 0 else { break }
                try? await Task.sleep(for: .seconds(delay))
            }
            if self.pendingRefresh?.request == pending.request && Date() >= deadline {
                self.finishTimedOutRefresh()
            }
        }
    }

    private func apply(_ file: JSONUsageImport, manualImport: Bool, now: Date) throws -> (added: Int, ignored: Int, rows: [ObservationDraft]) {
        let allowed = Dictionary(uniqueKeysWithValues: state.targets.map { ($0.id, Set($0.windows)) })
        let selected = manualImport ? file.observations : file.observations.filter { allowed[$0.targetID]?.contains($0.windowID) == true }
        let ignored = file.observations.count - selected.count
        var next = state
        let added = try next.insert(selected, origin: manualImport ? .fileImport : .localConnector, sourceName: file.sourceName, now: now)
        if added > 0 { try persist(next) }
        if !manualImport {
            defaults.set(now, forKey: fileReadKey)
            lastFileRead = now
        }
        return (added, ignored, selected)
    }

    private func beginRead(selecting url: URL? = nil, bookmark: Data? = nil, saveBookmark: Bool = false, manualImport: Bool = false) {
        guard !reading else { return }
        reading = true
        connectionMessage = nil
        readTask = Task {
            defer { if !Task.isCancelled { self.reading = false } }
            do {
                let read = try await Task.detached(priority: .userInitiated) {
                    try UsageImportFile.read(selecting: url, bookmark: bookmark, saveBookmark: saveBookmark)
                }.value
                guard !Task.isCancelled else { return }
                if let newBookmark = read.bookmark {
                    self.defaults.set(newBookmark, forKey: self.bookmarkKey)
                    self.defaults.set(read.displayName, forKey: self.nameKey)
                    self.connectionName = read.displayName
                }
                let result = try self.apply(read.file, manualImport: manualImport, now: Date())
                switch result.added {
                case 0: self.connectionMessage = "These readings are already saved."
                case 1: self.connectionMessage = "Saved 1 new reading."
                default: self.connectionMessage = "Saved \(result.added) new readings."
                }
                if result.ignored == 1 { self.connectionMessage = (self.connectionMessage ?? "") + " Skipped 1 inactive entry." }
                else if result.ignored > 1 { self.connectionMessage = (self.connectionMessage ?? "") + " Skipped \(result.ignored) inactive entries." }
            } catch {
                guard !Task.isCancelled else { return }
                self.connectionMessage = "Couldn’t read the file: \(error.localizedDescription)"
            }
        }
    }
}

private enum UsageImportFile {
    struct Result: Sendable {
        let file: JSONUsageImport
        let bookmark: Data?
        let displayName: String
    }

    struct Poll: Sendable {
        let file: JSONUsageImport?
        let receipt: UsageRefreshReceipt?
    }

    static func read(selecting: URL?, bookmark: Data?, saveBookmark: Bool) throws -> Result {
        try withAccess(selecting: selecting, bookmark: bookmark) { url, folder in
            let selected = folder ? url.appendingPathComponent("ai-usage.json") : url
            _ = requestCloudDownloadIfNeeded(selected)
            let raw = try coordinatedRead(selected, limit: UsageDisk.maxFileBytes)
            let newBookmark = try saveBookmark ? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) : nil
            return try Result(file: UsageDisk.parseImport(raw), bookmark: newBookmark, displayName: url.lastPathComponent)
        }
    }

    /// A single-file bookmark deliberately grants no access to, or request writes in, its parent.
    static func sendRequest(_ request: UsageRefreshRequest, to bookmark: Data, before deadline: Date) throws -> Bool {
        try withAccess(selecting: nil, bookmark: bookmark) { url, folder in
            guard folder else { return false }
            let target = url.appendingPathComponent(UsageRefreshRequest.fileName)
            let data = try JSONEncoder().encode(request)
            try rejectSymlink(target)
            var issue: NSError?
            var written: Swift.Result<Void, Error> = .failure(CocoaError(.fileWriteUnknown))
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &issue) { writable in
                written = Swift.Result {
                    guard Date() < deadline else { throw UsageError.featureUnavailable }
                    try rejectSymlink(target)
                    try rejectSymlink(writable)
                    if FileManager.default.fileExists(atPath: writable.path) {
                        guard try writable.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                        else { throw CocoaError(.fileWriteInvalidFileName) }
                    }
                    try data.write(to: writable, options: .atomic)
                }
            }
            if let issue { throw issue }
            try written.get()
            return true
        }
    }

    static func poll(bookmark: Data) -> Poll {
        (try? withAccess(selecting: nil, bookmark: bookmark) { url, folder in
            guard folder else { return Poll(file: nil, receipt: nil) }
            let selected = url.appendingPathComponent("ai-usage.json")
            let ack = url.appendingPathComponent(UsageRefreshReceipt.fileName)
            // Check both before reading. A cloud-only placeholder shouldn't prevent a ready
            // acknowledgement (or quota file) from being read in the same polling pass.
            let fileWaiting = requestCloudDownloadIfNeeded(selected)
            let receiptWaiting = requestCloudDownloadIfNeeded(ack)
            let file = fileWaiting ? nil : try? UsageDisk.parseImport(coordinatedRead(selected, limit: UsageDisk.maxFileBytes))
            let receipt = receiptWaiting ? nil : try? JSONDecoder().decode(
                UsageRefreshReceipt.self, from: coordinatedRead(ack, limit: UsageRefreshReceipt.maxBytes)
            )
            return Poll(file: file, receipt: receipt)
        }) ?? Poll(file: nil, receipt: nil)
    }

    private static func withAccess<T>(
        selecting: URL?, bookmark: Data?, operation: (URL, Bool) throws -> T
    ) throws -> T {
        var stale = false
        let url: URL
        if let selecting { url = selecting }
        else if let bookmark {
            url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        } else { throw UsageError.featureUnavailable }
        guard url.isFileURL, !stale else { throw UsageError.featureUnavailable }
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { url.stopAccessingSecurityScopedResource() }
        try rejectSymlink(url)
        let isDirectory = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        return try operation(url, isDirectory)
    }

    private static func rejectSymlink(_ url: URL) throws {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
    }

    /// Only prompt iCloud when it explicitly reports this scoped item has no local copy or is stale.
    /// A stale local copy remains readable and is still subject to the normal snapshot/receipt checks.
    private static func requestCloudDownloadIfNeeded(_ file: URL) -> Bool {
        guard (try? rejectSymlink(file)) != nil,
              let info = try? file.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
                                                            .ubiquitousItemIsDownloadingKey]),
              info.isUbiquitousItem == true,
              let status = info.ubiquitousItemDownloadingStatus,
              status == .downloaded || status == .notDownloaded else { return false }
        if info.ubiquitousItemIsDownloading != true {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        }
        return status == .notDownloaded
    }

    private static func coordinatedRead(_ file: URL, limit: Int) throws -> Data {
        try rejectSymlink(file)
        var issue: NSError?
        var read: Swift.Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: file, options: .withoutChanges, error: &issue) { readable in
            read = Swift.Result {
                try rejectSymlink(readable)
                let resource = try readable.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard resource.isRegularFile == true, resource.isSymbolicLink != true
                else { throw CocoaError(.fileReadUnsupportedScheme) }
                let handle = try FileHandle(forReadingFrom: readable)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw UsageError.fileTooLarge }
                return data
            }
        }
        if let issue { throw issue }
        return try read.get()
    }
}
