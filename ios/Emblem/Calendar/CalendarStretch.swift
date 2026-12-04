import SwiftUI

struct CalendarStretchDay {
    let events: [CalendarAgendaEvent]
    let interval: DateInterval
    let calendar: Calendar
    let now: Date
}

enum CalendarStretchWall: Equatable {
    case event(id: String, title: String)
    case noRoom
    case close
}

struct CalendarStretchMove: Equatable {
    let event: CalendarAgendaEvent
    let to: DateInterval

    var from: DateInterval { event.interval }
}

struct CalendarStretchPlan: Equatable {
    let id: UUID
    let event: CalendarAgendaEvent
    let end: Date
    let moves: [CalendarStretchMove]

    var quarters: Int { Int((end.timeIntervalSince(event.end) / CalendarStretch.Metrics.step).rounded()) }
}

enum CalendarStretchOutcome: Equatable {
    case plan([CalendarStretchMove])
    case blocked(CalendarStretchWall)
}

struct CalendarStretchDraft: Equatable {
    let event: CalendarAgendaEvent
    let steps: [[CalendarStretchMove]]
    let wall: CalendarStretchWall?
    var raw: CGFloat = 0
    var quarter = 0
    var held = 0
    var changedAt = Date.distantPast
    var pinned = false

    var maxQuarter: Int { steps.count }
    var end: Date { event.end.addingTimeInterval(Double(quarter) * CalendarStretch.Metrics.step) }
    var moves: [CalendarStretchMove] { quarter == 0 ? [] : steps[quarter - 1] }
}

enum CalendarStretchFailure: Equatable {
    case apply
    case undo(skipped: Int)
}

enum CalendarStretchPhase: Equatable {
    case idle
    case stretching(CalendarStretchDraft)
    case applying(CalendarStretchPlan)
    case committed(CalendarStretchPlan)
    case undoing(CalendarStretchPlan)
    case failed(UUID, CalendarStretchFailure)

    var isActive: Bool { if case .stretching = self { true } else { false } }

    var draft: CalendarStretchDraft? { if case .stretching(let draft) = self { draft } else { nil } }
}

enum CalendarStretchInput {
    case press(CalendarAgendaEvent, CalendarStretchDay)
    case drag(CGFloat, at: Date)
    case release(at: Date, id: UUID)
    case cancel
    case applied(UUID)
    case applyFailed(UUID)
    case undo(UUID)
    case compensated(UUID, skipped: Int)
    case expire(UUID)
}

enum CalendarStretchEffect: Equatable {
    case tick, collide, wall, success, failure
    case apply(CalendarStretchPlan)
    case compensate(CalendarStretchPlan)
}

enum CalendarStretch {
    enum Metrics {
        static let step: TimeInterval = 15 * 60
        static let quarter: CGFloat = 18
        static let lean: CGFloat = 2.2
        static let leanBlend: CGFloat = 0.85
        static let hysteresis: CGFloat = 3
        static let coyote: TimeInterval = 0.09
        static let rubberDimension: CGFloat = 60
        static let rubberCoefficient: CGFloat = 0.55
        static let settle = Animation.spring(response: 0.22, dampingFraction: 1)
        static let flight = Animation.spring(response: 0.72, dampingFraction: 0.86)
        static let collapse = Animation.spring(response: 0.3, dampingFraction: 1)
        static let stagger: TimeInterval = 0.18
    }

    static func quarter(raw: CGFloat, holding current: Int) -> Int {
        let nearest = Int((raw / Metrics.quarter).rounded())
        guard nearest != current else { return current }
        let distance = abs(raw - CGFloat(current) * Metrics.quarter)
        return distance > Metrics.quarter / 2 + Metrics.hysteresis ? nearest : current
    }

    static func visual(raw: CGFloat, limit: CGFloat, blend: CGFloat = Metrics.leanBlend) -> CGFloat {
        let half = Metrics.quarter / 2
        let snapped = (raw / Metrics.quarter).rounded() * Metrics.quarter
        let offset = raw - snapped
        let leaned = snapped + (offset < 0 ? -1 : 1) * pow(abs(offset) / half, Metrics.lean) * half
        let edge = raw + (leaned - raw) * blend
        guard edge > limit else { return edge }
        let past = edge - limit, dimension = Metrics.rubberDimension
        return limit + (1 - 1 / (past * Metrics.rubberCoefficient / dimension + 1)) * dimension
    }

    static func ceilQuarter(_ date: Date, calendar: Calendar) -> Date {
        let parts = calendar.dateComponents([.minute, .second, .nanosecond], from: date)
        let past = Double((parts.minute ?? 0) % 15 * 60 + (parts.second ?? 0)) + Double(parts.nanosecond ?? 0) / 1e9
        return past < 0.001 ? date : date.addingTimeInterval(Metrics.step - past)
    }

    static func plan(stretching event: CalendarAgendaEvent, to end: Date, in day: CalendarStretchDay)
        -> CalendarStretchOutcome
    {
        let window = CalendarDayPlan.window(day.interval, calendar: day.calendar)
        guard end <= window.end else { return .blocked(.close) }
        let timed = day.events.filter { !$0.isAllDay && $0.id != event.id }
        let colliding = timed.filter { event.end <= $0.start && $0.start < end }
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        if let wall = colliding.first(where: { !$0.movable(now: day.now) || $0.end > day.interval.end }) {
            return .blocked(.event(id: wall.id, title: wall.title))
        }
        let displaced = Set(colliding.map(\.id))
        var busy = timed.filter { !displaced.contains($0.id) }.map(\.interval)
        busy.append(DateInterval(start: event.start, end: end))
        let earliest = max(ceilQuarter(end, calendar: day.calendar), window.start)
        var moves: [CalendarStretchMove] = []
        for meeting in colliding {
            var slot = DateInterval(start: earliest, duration: meeting.interval.duration)
            while slot.end <= window.end, busy.contains(where: { $0.start < slot.end && slot.start < $0.end }) {
                slot = DateInterval(start: slot.start.addingTimeInterval(Metrics.step), duration: slot.duration)
            }
            guard slot.end <= window.end else { return .blocked(.noRoom) }
            moves.append(CalendarStretchMove(event: meeting, to: slot))
            busy.append(slot)
        }
        return .plan(moves)
    }

    static func holds(_ plan: CalendarStretchPlan, in day: CalendarStretchDay) -> Bool {
        Self.plan(stretching: plan.event, to: plan.end, in: day) == .plan(plan.moves)
    }

    static func steps(stretching event: CalendarAgendaEvent, in day: CalendarStretchDay)
        -> (steps: [[CalendarStretchMove]], wall: CalendarStretchWall?)
    {
        var steps: [[CalendarStretchMove]] = []
        while true {
            let end = event.end.addingTimeInterval(Double(steps.count + 1) * Metrics.step)
            switch plan(stretching: event, to: end, in: day) {
            case .plan(let moves): steps.append(moves)
            case .blocked(let wall): return (steps, wall)
            }
        }
    }

    static func landings(_ plan: CalendarStretchPlan, reduceMotion: Bool) -> [[String]] {
        let ids = plan.moves.reversed().map(\.event.id)
        return reduceMotion ? [ids] : ids.map { [$0] }
    }

    static func reduce(_ phase: CalendarStretchPhase, _ input: CalendarStretchInput)
        -> (CalendarStretchPhase, [CalendarStretchEffect])
    {
        switch (phase, input) {
        case (.idle, .press(let event, let day)), (.committed, .press(let event, let day)),
            (.failed, .press(let event, let day)):
            guard event.movable(now: day.now) else { return (phase, []) }
            let walk = steps(stretching: event, in: day)
            return (.stretching(CalendarStretchDraft(event: event, steps: walk.steps, wall: walk.wall)), [])
        case (.stretching(var draft), .drag(let raw, let at)):
            let before = draft
            draft.raw = max(0, raw)
            let free = quarter(raw: draft.raw, holding: draft.quarter)
            let target = min(free, draft.maxQuarter)
            if target != draft.quarter {
                draft.held = draft.quarter
                draft.quarter = target
                draft.changedAt = at
            }
            draft.pinned = free > draft.maxQuarter
            var effects: [CalendarStretchEffect] = []
            if draft.quarter != before.quarter { effects.append(.tick) }
            if draft.moves.count > before.moves.count { effects.append(.collide) }
            if draft.pinned, !before.pinned { effects.append(.wall) }
            return (.stretching(draft), effects)
        case (.stretching(let draft), .release(let at, let id)):
            let quarter = at.timeIntervalSince(draft.changedAt) < Metrics.coyote ? draft.held : draft.quarter
            guard quarter > 0 else { return (.idle, []) }
            let end = draft.event.end.addingTimeInterval(Double(quarter) * Metrics.step)
            let plan = CalendarStretchPlan(id: id, event: draft.event, end: end, moves: draft.steps[quarter - 1])
            return (.applying(plan), [.apply(plan)])
        case (.stretching, .cancel):
            return (.idle, [])
        case (.applying(let plan), .applied(let id)) where plan.id == id:
            return (.committed(plan), [.success])
        case (.applying(let plan), .applyFailed(let id)) where plan.id == id:
            return (.failed(id, .apply), [.failure])
        case (.committed(let plan), .undo(let id)) where plan.id == id:
            return (.undoing(plan), [.compensate(plan)])
        case (.undoing(let plan), .compensated(let id, let skipped)) where plan.id == id:
            return skipped == 0 ? (.idle, []) : (.failed(id, .undo(skipped: skipped)), [.failure])
        case (.committed(let plan), .expire(let id)) where plan.id == id:
            return (.idle, [])
        case (.failed(let failed, _), .expire(let id)) where failed == id:
            return (.idle, [])
        default:
            return (phase, [])
        }
    }
}

extension CalendarAgendaEvent {
    var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }

    func movable(now: Date) -> Bool { editable && !isAllDay && !invited && end > now }
}

struct CalendarStretchChange: Equatable {
    let identifier: String
    let id: String
    let from: DateInterval
    let to: DateInterval

    var reversed: CalendarStretchChange { CalendarStretchChange(identifier: identifier, id: id, from: to, to: from) }

    static func alias(_ event: CalendarAgendaEvent, in changes: [CalendarStretchChange]) -> CalendarAgendaEvent {
        guard case .device(let identifier, _) = event.source,
              let change = changes.first(where: { $0.identifier == identifier && $0.to == event.interval })
        else { return event }
        var event = event
        event.id = change.id
        return event
    }

    static func forward(_ plan: CalendarStretchPlan) -> [CalendarStretchChange] {
        let stretched = (plan.event, DateInterval(start: plan.event.start, end: plan.end))
        return ([stretched] + plan.moves.map { ($0.event, $0.to) }).compactMap { event, to in
            guard case .device(let identifier, _) = event.source else { return nil }
            return CalendarStretchChange(identifier: identifier, id: event.id, from: event.interval, to: to)
        }
    }
}

struct CalendarStretchLanding: Equatable {
    let plan: CalendarStretchPlan
    var landed: Set<String> = []
    var open = true
}
