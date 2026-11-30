import Foundation
import Testing
@testable import DashyCore

@Suite struct ActivityLogTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ m: Double) -> Date { t0.addingTimeInterval(m * 60) }

    @Test func segmentsFollowStateChanges() {
        let log = ActivityLog(file: nil)
        let a = UUID()
        log.record(a, title: "a", kind: .working, at: at(0))
        log.record(a, title: "a", kind: .working, at: at(5))   // no change, no event
        log.record(a, title: "a", kind: .needsYou, at: at(10))
        log.record(a, title: "a", kind: .working, at: at(30))
        log.record(a, title: "a", kind: .idle, at: at(40))
        let s = log.segments(since: at(-60), until: at(60))
        #expect(s.map(\.kind) == [.working, .needsYou, .working])
        #expect(s.map(\.duration) == [600, 1200, 600])
    }

    @Test func openSegmentRunsToNowAndIsClipped() {
        let log = ActivityLog(file: nil)
        let a = UUID()
        log.record(a, title: "a", kind: .working, at: at(0))
        let s = log.segments(since: at(10), until: at(25))
        #expect(s.count == 1)
        #expect(s[0].start == at(10))
        #expect(s[0].end == at(25))
    }

    @Test func firstIdleMakesNoSegmentAndRetainClosesGoneAgents() {
        let log = ActivityLog(file: nil)
        let a = UUID(), b = UUID()
        log.record(a, title: "a", kind: .idle, at: at(0))
        log.record(b, title: "b", kind: .working, at: at(0))
        log.retain(only: [a], at: at(20))
        let s = log.segments(since: at(-1), until: at(60))
        #expect(s.count == 1)
        #expect(s[0].agentId == b)
        #expect(s[0].duration == 1200)
    }

    @Test func statsCountOverlapOnce() {
        let log = ActivityLog(file: nil)
        let a = UUID(), b = UUID()
        log.record(a, title: "a", kind: .working, at: at(0))
        log.record(b, title: "b", kind: .working, at: at(10))
        log.record(a, title: "a", kind: .needsYou, at: at(20))
        log.record(b, title: "b", kind: .idle, at: at(30))
        log.record(a, title: "a", kind: .idle, at: at(50))
        let st = ActivityStats(log.segments(since: at(-1), until: at(60)))
        #expect(st.agents == 2)
        #expect(st.busy == 30 * 60)          // a 0–20 and b 10–30
        #expect(st.waited == 30 * 60)
        #expect(st.longestWait == 30 * 60)
    }

    @Test func reloadClosesWhatWasRunningAndPrunesOld() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let now = Date()
        let a = UUID(), old = UUID()
        let log = ActivityLog(file: file)
        log.record(old, title: "old", kind: .working, at: now.addingTimeInterval(-20 * 86400))
        log.record(old, title: "old", kind: .idle, at: now.addingTimeInterval(-20 * 86400 + 60))
        log.record(a, title: "a", kind: .working, at: now.addingTimeInterval(-600))
        log.record(UUID(), title: "c", kind: .working, at: now.addingTimeInterval(-300))   // the last thing the file saw
        log.flush()

        let again = ActivityLog(file: file, now: now)
        again.flush()
        let s = again.segments(since: now.addingTimeInterval(-30 * 86400), until: now)
        #expect(s.count == 1)
        #expect(s[0].agentId == a)
        // Closed at the last time the file saw, not stretched to now.
        #expect(abs(s[0].duration - 300) <= 1)
    }
}
