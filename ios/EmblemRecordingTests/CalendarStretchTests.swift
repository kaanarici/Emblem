import SwiftUI
import XCTest
@testable import Emblem

final class CalendarStretchTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        return calendar
    }()
    private static let midnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4)) ?? .now
    private static let quarter = CalendarStretch.Metrics.quarter

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        Self.midnight.addingTimeInterval(Double(hour * 3600 + minute * 60))
    }

    private func event(_ title: String, _ hour: Int, _ minute: Int, _ length: Int, google: Bool = false,
                       editable: Bool = true, invited: Bool = false, allDay: Bool = false) -> CalendarAgendaEvent {
        let start = allDay ? Self.midnight : at(hour, minute)
        return CalendarAgendaEvent(
            id: title, title: title, start: start, end: start.addingTimeInterval(Double(length * 60)), isAllDay: allDay,
            tint: .blue, invited: invited,
            source: google ? .google(account: "sam@example.com", url: nil) : .device(identifier: title, editable: editable))
    }

    private var thesis: CalendarAgendaEvent { event("Thesis draft", 10, 0, 60) }

    private var demo: [CalendarAgendaEvent] {
        [thesis, event("Vendor call", 11, 30, 30), event("1:1 with Priya", 12, 0, 30), event("Lunch with Sam", 13, 0, 60),
         event("Board sync", 14, 30, 60, google: true)]
    }

    private func day(_ events: [CalendarAgendaEvent], now: Date? = nil) -> CalendarStretchDay {
        let interval = DateInterval(start: Self.midnight, duration: 86_400)
        return CalendarStretchDay(events: events, interval: interval, calendar: Self.calendar,
                                  now: now ?? Self.midnight.addingTimeInterval(-86_400))
    }

    private func moves(_ outcome: CalendarStretchOutcome) throws -> [CalendarStretchMove] {
        guard case .plan(let moves) = outcome else {
            XCTFail("expected a plan, got \(outcome)")
            return []
        }
        return moves
    }

    private func pressed(_ event: CalendarAgendaEvent, _ events: [CalendarAgendaEvent]) -> CalendarStretchPhase {
        CalendarStretch.reduce(.idle, .press(event, day(events))).0
    }

    private func released(quarters: Int) -> (CalendarStretchPhase, CalendarStretchPlan?) {
        var phase = pressed(thesis, demo)
        let start = Date(timeIntervalSince1970: 1_000)
        phase = CalendarStretch.reduce(phase, .drag(CGFloat(quarters) * Self.quarter, at: start)).0
        let (next, effects) = CalendarStretch.reduce(phase, .release(at: start.addingTimeInterval(1), id: UUID()))
        guard case .apply(let plan)? = effects.first else { return (next, nil) }
        return (next, plan)
    }

    func testStretchingOverTwoMeetingsMovesThemToTheNextFreeSlots() throws {
        let moved = try moves(CalendarStretch.plan(stretching: thesis, to: at(13), in: day(demo)))
        XCTAssertEqual(moved.map(\.event.title), ["Vendor call", "1:1 with Priya"])
        XCTAssertEqual(moved.map(\.to.start), [at(14), at(15, 30)])
    }

    func testMovedMeetingsKeepTheirLengthAndOrder() throws {
        let moved = try moves(CalendarStretch.plan(stretching: thesis, to: at(14), in: day(demo)))
        XCTAssertEqual(moved.map(\.event.title), ["Vendor call", "1:1 with Priya", "Lunch with Sam"])
        XCTAssertEqual(moved.map(\.to.duration), moved.map(\.from.duration))
        XCTAssertEqual(moved.map(\.to.start), moved.map(\.to.start).sorted())
        XCTAssertTrue(moved.allSatisfy { $0.to.start >= at(14) })
    }

    func testBackToBackMeetingIsNotACollision() throws {
        XCTAssertEqual(try moves(CalendarStretch.plan(stretching: thesis, to: at(11, 30), in: day(demo))), [])
    }

    func testMeetingsAlreadyOverlappingTheEventStayPut() throws {
        let events = demo + [event("Office hours", 10, 30, 45)]
        let moved = try moves(CalendarStretch.plan(stretching: thesis, to: at(11, 45), in: day(events)))
        XCTAssertEqual(moved.map(\.event.title), ["Vendor call"])
    }

    func testReadOnlyEventStopsTheStretchAtItsStart() {
        let walls = [event("Board sync", 11, 30, 30, google: true), event("Shared", 11, 30, 30, editable: false),
                     event("Invite", 11, 30, 30, invited: true)]
        for wall in walls {
            XCTAssertEqual(CalendarStretch.plan(stretching: thesis, to: at(11, 45), in: day([thesis, wall])),
                           .blocked(.event(id: wall.id, title: wall.title)))
            XCTAssertEqual(CalendarStretch.steps(stretching: thesis, in: day([thesis, wall])).steps.count, 2)
        }
    }

    func testAllDayEventsAreIgnored() throws {
        let events = demo + [event("Holiday", 0, 0, 1440, allDay: true)]
        let moved = try moves(CalendarStretch.plan(stretching: thesis, to: at(13), in: day(events)))
        XCTAssertEqual(moved.map(\.to.start), [at(14), at(15, 30)])
    }

    func testDisplacedMeetingsLandOnQuarterHours() throws {
        let focus = event("Focus", 12, 50, 20)
        let events = [focus, event("Sync", 13, 15, 30)]
        let moved = try moves(CalendarStretch.plan(stretching: focus, to: at(13, 25), in: day(events, now: at(13, 7))))
        XCTAssertEqual(moved.map(\.to.start), [at(13, 30)])
    }

    func testStretchStopsWhenADisplacedMeetingWouldPassNinePM() {
        let late = event("Late", 19, 0, 60)
        let events = [late, event("Wrap", 20, 0, 45)]
        XCTAssertEqual(CalendarStretch.plan(stretching: late, to: at(20, 30), in: day(events)), .blocked(.noRoom))
        let walk = CalendarStretch.steps(stretching: late, in: day(events))
        XCTAssertEqual(walk.steps.count, 1)
        XCTAssertEqual(walk.wall, .noRoom)
    }

    func testMeetingsPushedBeforeEightLandAtEight() throws {
        let early = event("Early", 6, 0, 60)
        let events = [early, event("Gym", 7, 15, 30)]
        let moved = try moves(CalendarStretch.plan(stretching: early, to: at(7, 30), in: day(events)))
        XCTAssertEqual(moved.map(\.to.start), [at(8)])
    }

    func testReduceMotionLandsEveryMeetingAtOnce() throws {
        let plan = try XCTUnwrap(released(quarters: 8).1)
        XCTAssertEqual(CalendarStretch.landings(plan, reduceMotion: true), [["1:1 with Priya", "Vendor call"]])
        XCTAssertEqual(CalendarStretch.landings(plan, reduceMotion: false), [["1:1 with Priya"], ["Vendor call"]])
    }

    func testEdgeLeansIntoQuarterHours() {
        for step in 0...16 {
            let raw = CGFloat(step) * Self.quarter / 2
            XCTAssertEqual(CalendarStretch.visual(raw: raw, limit: 1_000), raw, accuracy: 0.0001)
        }
        var previous = -CGFloat.infinity
        for raw in stride(from: CGFloat(0), through: 300, by: 0.5) {
            let edge = CalendarStretch.visual(raw: raw, limit: 1_000)
            XCTAssertGreaterThanOrEqual(edge, previous)
            previous = edge
        }
        XCTAssertLessThan(CalendarStretch.visual(raw: Self.quarter + 4, limit: 1_000), Self.quarter + 4)
    }

    func testQuarterDoesNotFlickerAtTheHalfway() {
        var held = CalendarStretch.quarter(raw: 20, holding: 0)
        var seen: Set<Int> = []
        for raw in [25.5, 28.5, 25.5, 28.5, 26, 29] as [CGFloat] {
            held = CalendarStretch.quarter(raw: raw, holding: held)
            seen.insert(held)
        }
        XCTAssertEqual(seen, [1])
        XCTAssertEqual(CalendarStretch.quarter(raw: 31, holding: 1), 2)
    }

    func testPullingPastTheWallResistsAndNeverPassesSixtyPoints() {
        let limit = 3 * Self.quarter
        var previous = limit
        for past in stride(from: CGFloat(1), through: 5_000, by: 7) {
            let edge = CalendarStretch.visual(raw: limit + past, limit: limit)
            XCTAssertGreaterThan(edge, limit)
            XCTAssertLessThan(edge, limit + 60)
            XCTAssertLessThan(edge - limit, past)
            XCTAssertGreaterThanOrEqual(edge, previous)
            previous = edge
        }
    }

    func testLiftingRightAfterACrossingKeepsThePreviousQuarter() {
        let start = Date(timeIntervalSince1970: 1_000)
        var phase = pressed(thesis, demo)
        phase = CalendarStretch.reduce(phase, .drag(2 * Self.quarter, at: start)).0
        phase = CalendarStretch.reduce(phase, .drag(3 * Self.quarter, at: start.addingTimeInterval(0.5))).0
        let quick = CalendarStretch.reduce(phase, .release(at: start.addingTimeInterval(0.55), id: UUID())).1
        let slow = CalendarStretch.reduce(phase, .release(at: start.addingTimeInterval(0.7), id: UUID())).1
        guard case .apply(let early)? = quick.first, case .apply(let late)? = slow.first else {
            return XCTFail("release did not apply")
        }
        XCTAssertEqual(early.end, at(11, 30))
        XCTAssertEqual(late.end, at(11, 45))
    }

    func testReleasingTwiceAppliesOnce() {
        let (phase, plan) = released(quarters: 8)
        XCTAssertNotNil(plan)
        let again = CalendarStretch.reduce(phase, .release(at: .now, id: UUID()))
        XCTAssertEqual(again.0, phase)
        XCTAssertEqual(again.1, [])
    }

    func testPlanStopsHoldingWhenAMeetingArrivesInItsSlot() throws {
        let plan = try XCTUnwrap(released(quarters: 8).1)
        XCTAssertTrue(CalendarStretch.holds(plan, in: day(demo)))
        XCTAssertFalse(CalendarStretch.holds(plan, in: day(demo + [event("Dentist", 14, 0, 30)])))
    }

    func testStaleApplyFromAnOldPlanIsIgnored() throws {
        let (phase, plan) = released(quarters: 8)
        let id = try XCTUnwrap(plan?.id)
        let stale = CalendarStretch.reduce(phase, .applied(UUID()))
        XCTAssertEqual(stale.0, phase)
        XCTAssertEqual(stale.1, [])
        let landed = CalendarStretch.reduce(phase, .applied(id))
        XCTAssertEqual(landed.1, [.success])
        guard case .committed(let receipt) = landed.0 else { return XCTFail("not committed") }
        XCTAssertEqual(receipt.moves.map(\.to.start), [at(14), at(15, 30)])
    }

    func testUndoTwiceCompensatesOnce() throws {
        let (applying, plan) = released(quarters: 8)
        let id = try XCTUnwrap(plan?.id)
        let committed = CalendarStretch.reduce(applying, .applied(id)).0
        let (undoing, first) = CalendarStretch.reduce(committed, .undo(id))
        XCTAssertEqual(first.count, 1)
        let second = CalendarStretch.reduce(undoing, .undo(id))
        XCTAssertEqual(second.0, undoing)
        XCTAssertEqual(second.1, [])
        XCTAssertEqual(CalendarStretch.reduce(undoing, .compensated(id, skipped: 0)).0, .idle)
    }

    func testDraggingBackToTheStartCancels() {
        let start = Date(timeIntervalSince1970: 1_000)
        var phase = pressed(thesis, demo)
        phase = CalendarStretch.reduce(phase, .drag(3 * Self.quarter, at: start)).0
        phase = CalendarStretch.reduce(phase, .drag(0, at: start.addingTimeInterval(0.5))).0
        let (next, effects) = CalendarStretch.reduce(phase, .release(at: start.addingTimeInterval(1), id: UUID()))
        XCTAssertEqual(next, .idle)
        XCTAssertEqual(effects, [])
    }

    func testInviteYouDontOrganiseCannotBeStretched() {
        let invite = event("Design crit", 10, 0, 60, invited: true)
        XCTAssertEqual(pressed(invite, [invite]), .idle)
        XCTAssertTrue(pressed(thesis, demo).isActive)
    }

    func testPressingAnotherRowMidStretchChangesNothing() {
        let start = Date(timeIntervalSince1970: 1_000)
        var phase = pressed(thesis, demo)
        phase = CalendarStretch.reduce(phase, .drag(2 * Self.quarter, at: start)).0
        let vendor = event("Vendor call", 11, 30, 30)
        let (next, effects) = CalendarStretch.reduce(phase, .press(vendor, day(demo)))
        XCTAssertEqual(next, phase)
        XCTAssertEqual(effects, [])
    }

    private func stored(_ identifier: String, _ hour: Int, _ minute: Int, _ length: Int) -> CalendarAgendaEvent {
        let start = at(hour, minute)
        return CalendarAgendaEvent(
            id: "\(identifier)@\(hour):\(minute)", title: identifier, start: start,
            end: start.addingTimeInterval(Double(length * 60)), isAllDay: false, tint: .blue,
            source: .device(identifier: identifier, editable: true))
    }

    private func change(_ identifier: String, from: CalendarAgendaEvent, to hour: Int, _ minute: Int) -> CalendarStretchChange {
        let start = at(hour, minute)
        return CalendarStretchChange(identifier: identifier, id: from.id, from: from.interval,
                                     to: DateInterval(start: start, duration: from.interval.duration))
    }

    func testMovedMeetingKeepsItsRowAfterTheCalendarReloads() {
        let vendor = stored("Vendor call", 11, 30, 30)
        let moved = CalendarStretchChange.alias(stored("Vendor call", 14, 0, 30), in: [change("Vendor call", from: vendor, to: 14, 0)])
        XCTAssertEqual(moved.id, vendor.id)
        XCTAssertEqual(moved.interval, DateInterval(start: at(14), duration: 1800))
    }

    func testEditMadeAfterTheMoveIsNeverOverwritten() {
        let vendor = stored("Vendor call", 11, 30, 30)
        let edited = stored("Vendor call", 14, 0, 60)
        let shown = CalendarStretchChange.alias(edited, in: [change("Vendor call", from: vendor, to: 14, 0)])
        XCTAssertEqual(shown.interval, edited.interval)
    }

    func testTwoOccurrencesOfOneSeriesKeepTheirOwnRows() {
        let first = stored("Standup", 9, 0, 30), second = stored("Standup", 10, 0, 30)
        let changes = [change("Standup", from: first, to: 14, 0), change("Standup", from: second, to: 15, 0)]
        XCTAssertEqual(CalendarStretchChange.alias(stored("Standup", 14, 0, 30), in: changes).id, first.id)
        XCTAssertEqual(CalendarStretchChange.alias(stored("Standup", 15, 0, 30), in: changes).id, second.id)
    }
}
