import Foundation

enum UsageDisk {
    static let appGroup = "group.local.jongho.aiusage"
    static let fileName = "ai-usage-v1.json"
    static let widgetKind = "AIUsageRootWidget"
    static let maxFileBytes = 256 * 1_024

    static func sharedURL() throws -> URL {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        else { throw UsageError.sharedStorageUnavailable }
        return root.appendingPathComponent(fileName)
    }

    static func load(from url: URL) throws -> UsageState {
        guard FileManager.default.fileExists(atPath: url.path) else { return UsageState() }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 6 * 1_024 * 1_024 else { throw UsageError.invalidStore }
            let state = try JSONDecoder().decode(UsageState.self, from: data)
            guard state.schemaVersion == 1, state.targets.count <= UsageState.maxTargets,
                  state.observations.count <= UsageState.maxPendingObservations,
                  Set(state.targets.map(\.id)).count == state.targets.count,
                  Set(state.observations.map(\.id)).count == state.observations.count,
                  state.observations.map(\.draft.observedAt) == state.observations.map(\.draft.observedAt).sorted()
            else { throw UsageError.invalidStore }
            return state
        } catch { throw UsageError.invalidStore }
    }

    static func save(_ state: UsageState, to url: URL) throws {
        try JSONEncoder().encode(state).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func parseImport(_ data: Data) throws -> JSONUsageImport {
        guard data.count <= maxFileBytes else { throw UsageError.fileTooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let box = try dec.singleValueContainer()
            let text = try box.decode(String.self)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let time = iso.date(from: text) { return time }
            iso.formatOptions = [.withInternetDateTime]
            if let time = iso.date(from: text) { return time }
            throw DecodingError.dataCorruptedError(in: box, debugDescription: "RFC3339 timestamp required")
        }
        let file = try decoder.decode(JSONUsageImport.self, from: data)
        guard file.schemaVersion == 1 else { throw UsageError.unsupportedSchema }
        return file
    }
}

struct UsageChartPoint: Equatable, Identifiable {
    let hour: Int
    let used: Double
    var id: Int { hour }
}

enum UsageChart {
    static func points(
        state: UsageState, target: UsageTarget, window: LimitWindow,
        now: Date, calendar: Calendar = .autoupdatingCurrent
    ) -> [UsageChartPoint] {
        var bins: [Int: UsageObservation] = [:]
        let active = target.id == "antigravity" ? state.activeSourceLabel(target: target.id, at: now) : nil
        for row in state.observations
        where row.draft.targetID == target.id && row.draft.windowID == window
            && row.draft.observedAt <= now && calendar.isDate(row.draft.observedAt, inSameDayAs: now)
            && (target.id != "antigravity" || row.draft.sourceLabel == active) {
            let hour = calendar.component(.hour, from: row.draft.observedAt)
            if bins[hour].map({ $0.draft.observedAt <= row.draft.observedAt }) ?? true { bins[hour] = row }
        }
        return bins.keys.sorted().compactMap { hour in
            guard let row = bins[hour] else { return nil }
            return UsageChartPoint(hour: hour, used: 100 - row.draft.remainingPercent)
        }
    }

    /// Pre-render countdown frames, reusing the same saved readings until the normal refresh.
    static func widgetDisplayDates(after now: Date, refreshAt: Date, state: UsageState, visibleTargets: Int) -> [Date] {
        let showsCountdown = state.targets.prefix(max(0, visibleTargets)).contains { target in
            target.windows.contains { window in
                let reset = state.latest(target: target.id, window: window, at: now)?.draft.resetAt
                return (window.resetTimeRemainingFraction(resetAt: reset, now: now) ?? 0) > 0
            }
        }
        guard showsCountdown else { return [now] }
        let minimumSpacing: TimeInterval = 5 * 60
        var entries = [now]
        for offset in [10, 20] {
            let frame = now.addingTimeInterval(Double(offset) * 60)
            if refreshAt.timeIntervalSince(frame) >= minimumSpacing { entries.append(frame) }
        }
        // A nearer actual reset/midnight is useful even if WidgetKit requests its reload late.
        // Leave the normal 30-minute point to the existing refresh policy.
        if refreshAt.timeIntervalSince(now) < 30 * 60,
           refreshAt.timeIntervalSince(entries.last ?? now) >= minimumSpacing {
            entries.append(refreshAt)
        }
        return entries
    }

    static func widgetRefresh(after now: Date, state: UsageState, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let soon = now.addingTimeInterval(30 * 60)
        let midnight = calendar.nextDate(after: now, matching: .init(hour: 0, minute: 0, second: 0), matchingPolicy: .nextTime) ?? soon
        let resets = state.targets.flatMap { target in
            target.windows.compactMap { state.latest(target: target.id, window: $0, at: now)?.draft.resetAt }
        }.filter { $0 > now }.min() ?? soon
        return min(soon, midnight, resets)
    }
}

/// The phone sends only a request ID and a timestamp. Provider observations remain in ai-usage.json.
struct UsageRefreshRequest: Codable, Equatable, Sendable {
    static let fileName = "ai-usage-refresh-request.json"
    static let maxWait: TimeInterval = 120
    let schemaVersion: Int
    let requestID: String
    let requestedAt: String

    init(now: Date, id: UUID = UUID()) {
        self.schemaVersion = 1
        self.requestID = id.uuidString.lowercased()
        self.requestedAt = Self.formatter().string(from: now)
    }

    var time: Date? {
        guard schemaVersion == 1, UUID(uuidString: requestID)?.uuidString.lowercased() == requestID else { return nil }
        return Self.timestamp(requestedAt)
    }

    fileprivate static func timestamp(_ text: String) -> Date? {
        let formatter = Self.formatter()
        guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        return date
    }

    private static func formatter() -> ISO8601DateFormatter {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime]
        format.timeZone = TimeZone(secondsFromGMT: 0)
        return format
    }
}

struct UsageRefreshReceipt: Codable, Equatable, Sendable {
    static let fileName = "ai-usage-refresh-result.json"
    static let maxBytes = 4_096

    enum Status: String, Codable, Sendable {
        case updated, partial, noFreshData = "no_fresh_data"
    }

    let schemaVersion: Int
    let requestID: String
    let status: Status
    let completedAt: String

    func matches(_ request: UsageRefreshRequest, now: Date) -> Bool {
        guard schemaVersion == 1, requestID == request.requestID,
              let requestedAt = request.time,
              let completedAt = UsageRefreshRequest.timestamp(completedAt)
        else { return false }
        return completedAt >= requestedAt && completedAt <= now
    }
}

enum UsageRefreshProgress: Equatable {
    case waitingForMac, waitingForMacWithReadings, waitingForFile, updated, partial, noFreshData

    static func assess(
        request: UsageRefreshRequest, receipt: UsageRefreshReceipt?, accepted: [ObservationDraft], now: Date
    ) -> Self {
        guard let start = request.time else { return .waitingForMac }
        let hasNewReading = accepted.contains {
            $0.observedAt >= start && $0.observedAt <= now && $0.remainingPercent.isFinite
                && (0...100).contains($0.remainingPercent)
        }
        guard let receipt, receipt.matches(request, now: now) else {
            return hasNewReading ? .waitingForMacWithReadings : .waitingForMac
        }
        if receipt.status == .noFreshData { return .noFreshData }
        guard hasNewReading else { return .waitingForFile }
        return receipt.status == .partial ? .partial : .updated
    }

    var timeoutMessage: String {
        switch self {
        case .waitingForFile:
            "Your Mac replied, but the new readings didn’t arrive in time. Showing saved readings."
        case .waitingForMacWithReadings:
            "New readings arrived, but your Mac didn’t confirm the refresh."
        default:
            "No matching reply from your Mac in time. Showing saved readings."
        }
    }
}
