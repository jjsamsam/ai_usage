import Foundation

enum LimitWindow: String, Codable, CaseIterable, Identifiable, Sendable {
    case fiveHour, weekly, primary
    var id: String { rawValue }

    private var nominalDuration: TimeInterval? {
        switch self {
        case .fiveHour: 5 * 60 * 60
        case .weekly: 7 * 24 * 60 * 60
        case .primary: nil
        }
    }

    /// The remaining fraction of the configured window, not a fresh quota reading.
    func resetTimeRemainingFraction(resetAt: Date?, now: Date) -> Double? {
        guard let resetAt, let nominalDuration else { return nil }
        let seconds = resetAt.timeIntervalSince(now)
        guard seconds.isFinite else { return nil }
        return min(max(seconds / nominalDuration, 0), 1)
    }

    var title: String {
        switch self {
        case .fiveHour: "5-hour"
        case .weekly: "Weekly"
        case .primary: "Primary"
        }
    }
}

enum UsageTint: String, Codable, Identifiable, CaseIterable {
    case mint, amber, blue, orchid, rose, cyan
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mint: "Mint"
        case .amber: "Amber"
        case .blue: "Blue"
        case .orchid: "Orchid"
        case .rose: "Rose"
        case .cyan: "Cyan"
        }
    }
}

struct UsageTarget: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var model: String
    var tint: UsageTint
    var windows: [LimitWindow]

    static let gemini = Self(id: "gemini", name: "Gemini", model: "", tint: .cyan, windows: [.fiveHour, .weekly])

    static let initial: [Self] = [
        .init(id: "openai", name: "OpenAI", model: "Codex", tint: .mint, windows: [.fiveHour, .weekly]),
        .init(id: "claude", name: "Claude Code", model: "", tint: .amber, windows: [.fiveHour, .weekly]),
        .init(id: "antigravity", name: "Antigravity", model: "", tint: .blue, windows: [.fiveHour, .weekly]),
        gemini
    ]
}

enum ObservationOrigin: String, Codable, Equatable {
    case manual, fileImport, localConnector
    var title: String {
        switch self {
        case .manual: "Manual"
        case .fileImport: "Imported"
        case .localConnector: "Synced"
        }
    }
}

struct ObservationDraft: Codable, Equatable, Sendable {
    let targetID: String
    let windowID: LimitWindow
    let observedAt: Date
    let remainingPercent: Double
    let resetAt: Date?
    let sourceLabel: String?

    init(targetID: String, windowID: LimitWindow, observedAt: Date, remainingPercent: Double,
         resetAt: Date?, sourceLabel: String? = nil) {
        self.targetID = targetID
        self.windowID = windowID
        self.observedAt = observedAt
        self.remainingPercent = remainingPercent
        self.resetAt = resetAt
        self.sourceLabel = sourceLabel
    }
}

struct UsageObservation: Codable, Equatable, Identifiable {
    let draft: ObservationDraft
    let origin: ObservationOrigin
    let sourceName: String?
    var id: String { "\(draft.targetID)/\(draft.windowID.rawValue)/\(draft.observedAt.timeIntervalSinceReferenceDate)" }
}

struct JSONUsageImport: Codable, Sendable {
    let schemaVersion: Int
    let sourceName: String?
    let observations: [ObservationDraft]
}

enum UsageError: LocalizedError, Equatable {
    case invalidStore, featureUnavailable, tooManyTargets, invalidName, invalidWindows
    case emptyImport, fileTooLarge, unsupportedSchema, invalidObservation, duplicateObservation
    case futureObservation, unknownTarget, sharedStorageUnavailable, invalidSource
    var errorDescription: String? {
        switch self {
        case .invalidStore: "Saved data could not be read. The existing file was not changed."
        case .featureUnavailable: "This input is not supported."
        case .tooManyTargets: "You can add up to 12 items."
        case .invalidName: "Enter a name of 1–32 characters and a model of up to 24 characters."
        case .invalidWindows: "Choose one or two quota windows."
        case .emptyImport: "There are no readings to import."
        case .fileTooLarge: "The JSON file must be at most 256 KiB and contain no more than 1,000 readings."
        case .unsupportedSchema: "Only file format version 1 is supported."
        case .invalidObservation: "Check the remaining percentage (0–100%) and the reset time."
        case .duplicateObservation: "Two different readings have the same provider, quota window, and timestamp."
        case .futureObservation: "A reading cannot have a future timestamp."
        case .unknownTarget: "The file contains an unknown provider or quota window."
        case .sharedStorageUnavailable: "Could not open shared widget storage. Check the App Group for the app and widget."
        case .invalidSource: "Source names can be up to 48 characters and cannot contain line breaks."
        }
    }
}

struct UsageState: Codable, Equatable {
    static let maxTargets = 12
    static let maxPendingObservations = 10_000
    static let historyDays = 30
    var schemaVersion = 1
    var targets = UsageTarget.initial
    var observations: [UsageObservation] = []

    enum CodingKeys: String, CodingKey { case schemaVersion, targets, observations }

    /// Called only by the app's one-time migration after a successful store load.
    mutating func appendBuiltInGeminiIfEligible() -> Bool {
        guard targets.count < Self.maxTargets else { return false }
        let customGeminiNames: Set<String> = ["gemini", "gemini apps", "google gemini", "google gemini apps"]
        let alreadyPresent = targets.contains { target in
            if target.id == UsageTarget.gemini.id { return true }
            let name = target.name
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return customGeminiNames.contains(name)
        }
        guard !alreadyPresent else { return false }
        targets.append(.gemini)
        return true
    }

    mutating func saveTarget(_ incoming: UsageTarget) throws {
        var item = incoming
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        item.model = item.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.name.isEmpty, item.name.count <= 32, item.model.count <= 24,
              !item.name.contains(where: \.isNewline), !item.model.contains(where: \.isNewline),
              !item.id.isEmpty, item.id.count <= 64
        else { throw UsageError.invalidName }
        guard (1...2).contains(item.windows.count), Set(item.windows).count == item.windows.count
        else { throw UsageError.invalidWindows }
        if let position = targets.firstIndex(where: { $0.id == item.id }) {
            targets[position] = item
            observations.removeAll { $0.draft.targetID == item.id && !item.windows.contains($0.draft.windowID) }
        } else {
            guard targets.count < Self.maxTargets else { throw UsageError.tooManyTargets }
            targets.append(item)
        }
    }

    mutating func removeTargets(_ indices: IndexSet) {
        let deleted = Set(indices.compactMap { targets.indices.contains($0) ? targets[$0].id : nil })
        targets.removeAll { deleted.contains($0.id) }
        observations.removeAll { deleted.contains($0.draft.targetID) }
    }

    mutating func swapTarget(id: String, by offset: Int) {
        guard let pos = targets.firstIndex(where: { $0.id == id }), targets.indices.contains(pos + offset) else { return }
        targets.swapAt(pos, pos + offset)
    }

    func activeSourceLabel(target id: String, at now: Date) -> String? {
        observations.last { $0.draft.targetID == id && $0.draft.observedAt <= now }?.draft.sourceLabel
    }

    func latest(target id: String, window: LimitWindow, at now: Date) -> UsageObservation? {
        let group = id == "antigravity" ? activeSourceLabel(target: id, at: now) : nil
        return observations.last { $0.draft.targetID == id && $0.draft.windowID == window && $0.draft.observedAt <= now
            && (id != "antigravity" || $0.draft.sourceLabel == group) }
    }

    func lastUpdate(at now: Date) -> Date? {
        observations.last { $0.draft.observedAt <= now }?.draft.observedAt
    }

    mutating func insert(_ drafts: [ObservationDraft], origin: ObservationOrigin, sourceName: String? = nil, now: Date) throws -> Int {
        guard !drafts.isEmpty else { throw UsageError.emptyImport }
        guard drafts.count <= 1_000 else { throw UsageError.fileTooLarge }
        let source = sourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let source, source.count > 48 || source.rangeOfCharacter(from: .controlCharacters) != nil { throw UsageError.invalidSource }
        let byID = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, Set($0.windows)) })
        var rowsByID = Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) })
        var added = 0
        let minDate = now.addingTimeInterval(-Double(Self.historyDays) * 86_400)
        for draft in drafts {
            guard byID[draft.targetID]?.contains(draft.windowID) == true else { throw UsageError.unknownTarget }
            if let label = draft.sourceLabel {
                guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      label.count <= 48, label.rangeOfCharacter(from: .controlCharacters) == nil
                else { throw UsageError.invalidSource }
            }
            guard draft.observedAt <= now else { throw UsageError.futureObservation }
            guard draft.observedAt >= minDate, draft.remainingPercent.isFinite,
                  (0...100).contains(draft.remainingPercent),
                  draft.resetAt.map({ $0 >= draft.observedAt && $0.timeIntervalSince(draft.observedAt) <= 31 * 86_400 }) ?? true
            else { throw UsageError.invalidObservation }
            let row = UsageObservation(draft: draft, origin: origin, sourceName: source?.isEmpty == false ? source : nil)
            if let prior = rowsByID[row.id] {
                guard prior.draft == draft else { throw UsageError.duplicateObservation }
            } else {
                rowsByID[row.id] = row
                added += 1
            }
        }
        // Keep the most recent observation per window even after its chart history has expired.
        var keptWindows: Set<String> = []
        let descending = rowsByID.values.sorted { ($0.draft.observedAt, $0.id) > ($1.draft.observedAt, $1.id) }
        observations = descending.filter { row in
            let key = "\(row.draft.targetID)/\(row.draft.windowID.rawValue)"
            let first = keptWindows.insert(key).inserted
            return first || row.draft.observedAt >= minDate
        }.prefix(Self.maxPendingObservations).reversed()
        return added
    }
}
