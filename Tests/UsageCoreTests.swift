import Foundation
import XCTest
@testable import UsageCore

final class UsageCoreTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_767_268_800)
    func row(_ value: Double = 60, target: String = "openai", window: LimitWindow = .fiveHour,
             ago: Double = 0, reset: Double? = nil, label: String? = nil) -> ObservationDraft {
        .init(targetID: target, windowID: window,
              observedAt: now.addingTimeInterval(-ago), remainingPercent: value,
              resetAt: reset.map { now.addingTimeInterval($0) }, sourceLabel: label)
    }

    func testIndependentWindowsAndAtomicRejection() throws {
        var state = UsageState()
        XCTAssertEqual(try state.insert([row(), row(83, window: .weekly)], origin: .manual, now: now), 2)
        XCTAssertEqual(state.latest(target: "openai", window: .fiveHour, at: now)?.draft.remainingPercent, 60)
        XCTAssertEqual(state.latest(target: "openai", window: .weekly, at: now)?.draft.remainingPercent, 83)
        XCTAssertEqual(try state.insert([row()], origin: .fileImport, now: now), 0)
        let before = state
        for input in [
            [row(50, ago: 300), row(2)],
            [row(50, ago: 300), row(102)],
            [row(50, ago: 300), row(12, target: "unknown")],
            [row(50, ago: 300), row(12, ago: -60)],
            [row(50, ago: 300), row(12, reset: -1)],
            [row(50, ago: 300), row(12, label: "bad\nlabel")],
        ] {
            XCTAssertThrowsError(try state.insert(input, origin: .fileImport, now: now))
            XCTAssertEqual(state, before)
        }
    }

    func testAntigravityGroupsDoNotMixWindowsOrHours() throws {
        var state = UsageState()
        let target = try XCTUnwrap(state.targets.first { $0.id == "antigravity" })
        let one = "Antigravity · Gemini Models"
        let two = "Antigravity · Claude and GPT"
        _ = try state.insert([row(12, target: target.id, ago: 3_600, label: one),
                          row(66, target: target.id, window: .weekly, ago: 3_600, label: one),
                          row(74, target: target.id, label: two)], origin: .localConnector, now: now)
        XCTAssertEqual(state.activeSourceLabel(target: target.id, at: now), two)
        XCTAssertNil(state.latest(target: target.id, window: .weekly, at: now))
        XCTAssertEqual(state.latest(target: target.id, window: .fiveHour, at: now)?.draft.remainingPercent, 74)
        XCTAssertEqual(UsageChart.points(state: state, target: target, window: .fiveHour, now: now).map(\.used), [26])
    }

    func testChartUsesLocalTodayAndLatestObservationPerHour() throws {
        var state = UsageState()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        _ = try state.insert([row(10, ago: 172_800), row(5, ago: 3_600), row(30, ago: 10), row(25)], origin: .manual, now: now)
        let target = try XCTUnwrap(state.targets.first)
        let chart = UsageChart.points(state: state, target: target, window: .fiveHour, now: now, calendar: utc)
        XCTAssertEqual(chart.count, 2)
        XCTAssertEqual(chart.map(\.used), [70, 75])
        XCTAssertTrue(UsageChart.points(state: state, target: target, window: .weekly, now: now, calendar: utc).isEmpty)
    }

    func testLocalStoreRoundTripReordersAndRemovesHistory() throws {
        let disk = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: disk) }
        var state = try UsageDisk.load(from: disk)
        _ = try state.insert([row()], origin: .manual, now: now)
        state.swapTarget(id: "openai", by: 1)
        XCTAssertEqual(state.targets.first?.id, "claude")
        try UsageDisk.save(state, to: disk)
        XCTAssertEqual(try UsageDisk.load(from: disk), state)
        state.removeTargets(IndexSet(integer: 1))
        XCTAssertNil(state.latest(target: "openai", window: .fiveHour, at: now))
        XCTAssertNil(state.targets.first { $0.id == "openai" })
        try Data("invalid".utf8).write(to: disk)
        XCTAssertThrowsError(try UsageDisk.load(from: disk))
    }

    func testImportRejectsUnknownSchemaAndParsesBothExplicitTimestampPrecisions() throws {
        let valid = """
        {"schemaVersion":1,"sourceName":"fixture","observations":[{"targetID":"openai","windowID":"fiveHour","observedAt":"2026-12-16T12:00:00.021Z","remainingPercent":72,"resetAt":"2026-12-16T17:00:00Z","sourceLabel":"Codex app server"}]}
        """
        let data = Data(valid.utf8)
        let file = try UsageDisk.parseImport(data)
        XCTAssertEqual(file.observations.first?.sourceLabel, "Codex app server")
        XCTAssertEqual(file.observations.first?.remainingPercent, 72)
        XCTAssertThrowsError(try UsageDisk.parseImport(Data(valid.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2").utf8)))
        XCTAssertThrowsError(try UsageDisk.parseImport(Data(repeating: 0, count: UsageDisk.maxFileBytes + 1)))
    }

    func testTimelineRequestsNearestKnownBoundaryWithoutAssumingNewValue() throws {
        var state = UsageState()
        _ = try state.insert([row(31, reset: 600)], origin: .manual, now: now)
        XCTAssertEqual(UsageChart.widgetRefresh(after: now, state: state), now.addingTimeInterval(600))
        XCTAssertEqual(state.latest(target: "openai", window: .fiveHour, at: now.addingTimeInterval(700))?.draft.remainingPercent, 31)
    }
}

extension UsageCoreTests {
    func testRefreshWireFormatAndStrictReceiptMatching() throws {
        let id = try XCTUnwrap(UUID(uuidString: "01234567-0000-4000-8000-0123456789ab"))
        let request = UsageRefreshRequest(now: now.addingTimeInterval(0.7), id: id)
        let encoded = try JSONEncoder().encode(request)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(Set(wire.keys), ["schemaVersion", "requestID", "requestedAt"])
        XCTAssertEqual(wire["schemaVersion"] as? Int, 1)
        XCTAssertEqual(wire["requestID"] as? String, "01234567-0000-4000-8000-0123456789ab")
        XCTAssertEqual(wire["requestedAt"] as? String, "2026-01-01T12:00:00Z")
        XCTAssertEqual(request.time, now)

        let matching = UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID,
                                           status: .updated, completedAt: request.requestedAt)
        XCTAssertTrue(matching.matches(request, now: now))
        for bad in [
            UsageRefreshReceipt(schemaVersion: 2, requestID: request.requestID, status: .updated, completedAt: request.requestedAt),
            UsageRefreshReceipt(schemaVersion: 1, requestID: UUID().uuidString.lowercased(), status: .updated, completedAt: request.requestedAt),
            UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID, status: .updated, completedAt: "2026-01-01T11:59:59Z"),
            UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID, status: .updated, completedAt: "2026-01-01T12:00:01Z"),
            UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID, status: .updated, completedAt: "2026-01-01T12:00:00"),
        ] {
            XCTAssertFalse(bad.matches(request, now: now))
        }
    }

    func testRefreshNeedsBothMatchingReceiptAndFreshAcceptedQuotaInAnyArrivalOrder() {
        let request = UsageRefreshRequest(now: now)
        let updated = UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID,
                                          status: .updated, completedAt: request.requestedAt)
        let partial = UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID,
                                          status: .partial, completedAt: request.requestedAt)
        let noData = UsageRefreshReceipt(schemaVersion: 1, requestID: request.requestID,
                                         status: .noFreshData, completedAt: request.requestedAt)
        func result(_ receipt: UsageRefreshReceipt?, _ accepted: [ObservationDraft]) -> UsageRefreshProgress {
            UsageRefreshProgress.assess(request: request, receipt: receipt, accepted: accepted, now: now)
        }
        XCTAssertEqual(result(nil, []), .waitingForMac)
        XCTAssertEqual(result(nil, [row()]), .waitingForMacWithReadings) // quota arrives first
        XCTAssertEqual(result(nil, [row(71, ago: 1)]), .waitingForMac)
        let unrelated = UsageRefreshReceipt(schemaVersion: 1, requestID: UUID().uuidString.lowercased(),
                                             status: .updated, completedAt: request.requestedAt)
        XCTAssertEqual(result(unrelated, [row()]), .waitingForMacWithReadings)
        XCTAssertEqual(result(updated, [row(71, ago: 1)]), .waitingForFile) // acknowledgement arrives first
        XCTAssertEqual(result(updated, [row(42, ago: -1)]), .waitingForFile)
        XCTAssertEqual(result(updated, [row(-2), row(.infinity)]), .waitingForFile)
        XCTAssertEqual(result(updated, [row()]), .updated)
        XCTAssertEqual(result(partial, []), .waitingForFile)
        XCTAssertEqual(result(partial, [row()]), .partial)
        XCTAssertEqual(result(noData, []), .noFreshData)
        XCTAssertEqual(result(noData, [row()]), .noFreshData)
    }
}

extension UsageCoreTests {
    func testBuiltInGeminiHasIndependentWindowsAfterExistingThree() throws {
        var state = UsageState()
        XCTAssertEqual(state.targets.map(\.id), ["openai", "claude", "antigravity", "gemini"])
        let gemini = try XCTUnwrap(state.targets.last)
        XCTAssertEqual(gemini.windows, [.fiveHour, .weekly])
        XCTAssertFalse(state.appendBuiltInGeminiIfEligible())
        XCTAssertEqual(try state.insert([
            row(72, target: "antigravity", label: "Antigravity · Gemini Models"),
            row(18, target: "gemini", label: "Gemini Apps · Usage Limits"),
            row(67, target: "gemini", window: .weekly, label: "Gemini Apps · Usage Limits")
        ], origin: .localConnector, now: now), 3)
        XCTAssertEqual(state.latest(target: "antigravity", window: .fiveHour, at: now)?.draft.remainingPercent, 72)
        XCTAssertEqual(state.latest(target: "gemini", window: .fiveHour, at: now)?.draft.remainingPercent, 18)
        XCTAssertEqual(state.latest(target: "gemini", window: .weekly, at: now)?.draft.remainingPercent, 67)
    }

    func testGeminiMigrationAppendsWithoutChangingExistingOrderOrReadings() throws {
        var state = UsageState()
        state.removeTargets(IndexSet(integer: 3))
        state.swapTarget(id: "antigravity", by: -1)
        _ = try state.insert([row(61, target: "openai", window: .weekly)], origin: .manual, now: now)
        let before = state
        XCTAssertTrue(state.appendBuiltInGeminiIfEligible())
        XCTAssertEqual(Array(state.targets.dropLast()), before.targets)
        XCTAssertEqual(state.observations, before.observations)
        XCTAssertEqual(state.targets.last, .gemini)
        XCTAssertFalse(state.appendBuiltInGeminiIfEligible())
    }

    func testGeminiMigrationPreservesCustomProvidersAndFullLists() throws {
        var state = UsageState()
        state.removeTargets(IndexSet(integer: 3))
        let custom = UsageTarget(id: "my-google", name: " GOOGLE   Gemini Apps ", model: "My model", tint: .rose, windows: [.primary])
        try state.saveTarget(custom)
        _ = try state.insert([row(44, target: custom.id, window: .primary)], origin: .manual, now: now)
        let customState = state
        XCTAssertFalse(state.appendBuiltInGeminiIfEligible())
        XCTAssertEqual(state, customState)

        state.removeTargets(IndexSet(integer: 3))
        // Antigravity's model label is not a standalone Gemini provider.
        state.targets[2].model = "Gemini"
        for index in 0..<(UsageState.maxTargets - state.targets.count) {
            try state.saveTarget(.init(id: "custom-\(index)", name: "Provider \(index)", model: "",
                                       tint: .orchid, windows: [.primary]))
        }
        let full = state
        XCTAssertFalse(state.appendBuiltInGeminiIfEligible())
        XCTAssertEqual(state, full)
        state.removeTargets(IndexSet(integer: 11))
        XCTAssertTrue(state.appendBuiltInGeminiIfEligible())
        XCTAssertEqual(state.targets.count, UsageState.maxTargets)
    }
}

extension UsageCoreTests {
    func testResetCountdownUsesNominalWindowAndClampsWithoutMakingUpResets() {
        let fiveHours: TimeInterval = 18_000
        let week: TimeInterval = 604_800
        XCTAssertEqual(LimitWindow.fiveHour.resetTimeRemainingFraction(resetAt: now.addingTimeInterval(fiveHours / 2), now: now), 0.5)
        XCTAssertEqual(LimitWindow.weekly.resetTimeRemainingFraction(resetAt: now.addingTimeInterval(week / 4), now: now), 0.25)
        XCTAssertEqual(LimitWindow.fiveHour.resetTimeRemainingFraction(resetAt: now.addingTimeInterval(fiveHours + 1), now: now), 1)
        XCTAssertEqual(LimitWindow.weekly.resetTimeRemainingFraction(resetAt: now.addingTimeInterval(week * 2), now: now), 1)
        XCTAssertEqual(LimitWindow.fiveHour.resetTimeRemainingFraction(resetAt: now, now: now), 0)
        XCTAssertEqual(LimitWindow.weekly.resetTimeRemainingFraction(resetAt: now.addingTimeInterval(-15), now: now), 0)
        XCTAssertNil(LimitWindow.fiveHour.resetTimeRemainingFraction(resetAt: nil, now: now))
        XCTAssertNil(LimitWindow.primary.resetTimeRemainingFraction(resetAt: now.addingTimeInterval(600), now: now))
    }

    func testWidgetCountdownFramesHonorVisibleWindowsAndKeepRefreshBoundaries() throws {
        var state = UsageState()
        _ = try state.insert([row(41, reset: 2_400)], origin: .manual, now: now)
        let later = UsageChart.widgetRefresh(after: now, state: state)
        XCTAssertEqual(later, now.addingTimeInterval(1_800))
        let dates = UsageChart.widgetDisplayDates(after: now, refreshAt: later, state: state, visibleTargets: 1)
        XCTAssertEqual(dates.map { $0.timeIntervalSince(now) }, [0, 600, 1_200])
        XCTAssertTrue(zip(dates, dates.dropFirst()).allSatisfy { $1.timeIntervalSince($0) >= 300 })
        XCTAssertEqual(UsageChart.widgetDisplayDates(after: now, refreshAt: later, state: state, visibleTargets: 0), [now])

        let close = now.addingTimeInterval(730) // 10m tick would be too close to the reset/midnight.
        XCTAssertEqual(UsageChart.widgetDisplayDates(after: now, refreshAt: close, state: state, visibleTargets: 1), [now, close])
        let soon = now.addingTimeInterval(120)
        XCTAssertEqual(UsageChart.widgetDisplayDates(after: now, refreshAt: soon, state: state, visibleTargets: 1), [now])
        state.swapTarget(id: "openai", by: 1)
        XCTAssertEqual(UsageChart.widgetDisplayDates(after: now, refreshAt: later, state: state, visibleTargets: 1), [now])

        var expiring = UsageState()
        _ = try expiring.insert([row(24, reset: 650)], origin: .manual, now: now)
        let reset = UsageChart.widgetRefresh(after: now, state: expiring)
        let frame = try XCTUnwrap(UsageChart.widgetDisplayDates(after: now, refreshAt: reset, state: expiring,
                                                              visibleTargets: 1).last)
        XCTAssertEqual(reset, now.addingTimeInterval(650))
        XCTAssertEqual(frame, reset)
        let reading = expiring.latest(target: "openai", window: .fiveHour, at: frame)
        XCTAssertEqual(reading?.draft.remainingPercent, 24) // only the time ring expires
        XCTAssertEqual(LimitWindow.fiveHour.resetTimeRemainingFraction(resetAt: reading?.draft.resetAt, now: frame), 0)
    }
}

extension UsageCoreTests {
    func testRefreshTimeoutDistinguishesUnconfirmedMacFromDelayedUsageFile() {
        XCTAssertTrue(UsageRefreshProgress.waitingForMac.timeoutMessage.contains("No matching reply"))
        XCTAssertTrue(UsageRefreshProgress.waitingForFile.timeoutMessage.contains("new readings didn’t arrive"))
        XCTAssertTrue(UsageRefreshProgress.waitingForMacWithReadings.timeoutMessage.contains("didn’t confirm"))
        XCTAssertNotEqual(UsageRefreshProgress.waitingForMac.timeoutMessage,
                          UsageRefreshProgress.waitingForFile.timeoutMessage)
    }
}
