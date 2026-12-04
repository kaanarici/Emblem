import SwiftUI

struct CalendarStretchEdge: Equatable {
    var extra: CGFloat = 0
    var detail: String?

    var active: Bool { detail != nil }
}

struct CalendarStretchPulse: Equatable {
    var effect = CalendarStretchEffect.tick
    var count = 0

    func next(_ effect: CalendarStretchEffect) -> CalendarStretchPulse {
        CalendarStretchPulse(effect: effect, count: count + 1)
    }

    var feedback: SensoryFeedback? {
        switch effect {
        case .tick: EmblemHaptic.select
        case .collide: EmblemHaptic.stretchCollide
        case .wall: EmblemHaptic.stretchWall
        case .success: EmblemHaptic.saved
        case .failure: EmblemHaptic.failed
        case .apply, .compensate: nil
        }
    }
}

struct CalendarStretchBlock {
    let event: CalendarAgendaEvent
    let end: Date
    let extra: CGFloat
    let live: Bool
    let pinned: Bool
    let tucked: [CalendarStretchMove]
    var closing = false
}

extension CalendarStretchPhase {
    var receiptID: UUID? {
        switch self {
        case .committed(let plan): plan.id
        case .failed(let id, _): id
        default: nil
        }
    }
}

extension CalendarAgendaFeed {
    var tucked: [CalendarStretchMove] {
        if let draft = stretch.draft { return draft.moves }
        guard let landing else { return [] }
        return landing.plan.moves.filter { !landing.landed.contains($0.event.id) }
    }

    var held: [DateInterval] { landing == nil ? [] : tucked.map(\.to) }

    func agenda(_ events: [CalendarAgendaEvent]) -> [CalendarAgendaEvent] {
        let hidden = Set(tucked.map(\.event.id))
        let stretched = stretch.draft.map { ($0.event.id, $0.end) }
            ?? landing.flatMap { $0.open ? ($0.plan.event.id, $0.plan.end) : nil }
        return events.filter { !hidden.contains($0.id) }.map { event in
            guard let stretched, stretched.0 == event.id else { return event }
            var event = event
            event.end = stretched.1
            return event
        }
    }

    func block(for id: String, reduceMotion: Bool) -> CalendarStretchBlock? {
        let chips = CGFloat(tucked.count) * 42
        if let draft = stretch.draft, draft.event.id == id {
            let limit = CGFloat(draft.maxQuarter) * CalendarStretch.Metrics.quarter
            let edge = CalendarStretch.visual(raw: draft.raw, limit: limit, blend: reduceMotion ? 0 : 0.85)
            return CalendarStretchBlock(event: draft.event, end: draft.end, extra: max(edge, chips), live: true,
                                        pinned: draft.pinned, tucked: tucked)
        }
        guard let landing, landing.plan.event.id == id else { return nil }
        let edge = landing.open ? CGFloat(landing.plan.quarters) * CalendarStretch.Metrics.quarter : 0
        return CalendarStretchBlock(event: landing.plan.event, end: landing.plan.end, extra: max(edge, chips),
                                    live: false, pinned: false, tucked: tucked, closing: !landing.open)
    }

    func wallID(_ id: String) -> Bool {
        guard let draft = stretch.draft, draft.quarter == draft.maxQuarter, draft.raw > 0,
              case .event(let wall, _)? = draft.wall else { return false }
        return wall == id
    }

    func extend(_ event: CalendarAgendaEvent, by quarters: Int, in day: CalendarStretchDay) {
        send(.press(event, day))
        guard let draft = stretch.draft, draft.event.id == event.id else { return }
        guard draft.maxQuarter >= quarters else {
            send(.cancel)
            AccessibilityNotification.Announcement(CalendarStretchCopy.blocked(draft.wall)).post()
            return
        }
        let at = Date.now
        send(.drag(CGFloat(quarters) * CalendarStretch.Metrics.quarter, at: at))
        send(.release(at: at.addingTimeInterval(1), id: UUID()))
    }
}

enum CalendarStretchCopy {
    private static func strong(_ text: String) -> AttributedString {
        var value = AttributedString(text)
        value.foregroundColor = Theme.ink
        value.font = .system(size: 17, weight: .semibold)
        return value
    }

    static func receipt(_ phase: CalendarStretchPhase, calendar: Calendar) -> AttributedString? {
        switch phase {
        case .committed(let plan):
            switch plan.moves.count {
            case 0:
                return strong(plan.event.title) + AttributedString(" until ")
                    + strong(CalendarClock.spoken(plan.end, calendar: calendar))
            case 1:
                return AttributedString("Moved ") + strong(plan.moves[0].event.title) + AttributedString(" to ")
                    + strong(CalendarClock.spoken(plan.moves[0].to.start, calendar: calendar))
            case let count:
                return strong("\(count)") + AttributedString(" moved")
            }
        case .failed(_, .apply): return AttributedString("Nothing moved. Try again.")
        case .failed(_, .undo(let skipped)): return AttributedString("Couldn't undo \(skipped)")
        default: return nil
        }
    }

    static func announcement(_ plan: CalendarStretchPlan, calendar: Calendar) -> String {
        let ends = "\(plan.event.title) now ends \(CalendarClock.spoken(plan.end, calendar: calendar))."
        return plan.moves.isEmpty ? ends : "\(ends) \(plan.moves.count) moved."
    }

    static func blocked(_ wall: CalendarStretchWall?) -> String {
        guard case .event(_, let title) = wall else { return "Can't extend." }
        return "Can't extend. \(title) is in the way."
    }

    static func detail(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        CalendarClock.range(start, end, calendar: calendar) + " · "
            + CalendarClock.duration(Int(end.timeIntervalSince(start) / 60))
    }
}

struct CalendarStretchRow: View {
    let event: CalendarAgendaEvent
    let day: CalendarStretchDay
    let feed: CalendarAgendaFeed
    let namespace: Namespace.ID
    let now: Date?
    var emphasized = false
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    private static let knob = CGPoint(x: CalendarMetrics.content - 10.5, y: 13.5)

    var body: some View {
        let block = feed.block(for: event.id, reduceMotion: reduceMotion)
        let open = block.flatMap { $0.closing ? nil : $0 }
        let shown = open?.event ?? event
        CalendarEventRow(
            event: shown, calendar: day.calendar, now: now, emphasized: emphasized,
            stretch: CalendarStretchEdge(
                extra: block?.extra ?? 0,
                detail: open.map { CalendarStretchCopy.detail($0.event.start, $0.end, calendar: day.calendar) }))
            .background {
                if let block {
                    card(live: block.live, pinned: block.pinned)
                        .animation(block.closing ? .easeOut(duration: 0.2).delay(0.3) : nil) {
                            $0.opacity(block.closing ? 0 : 1)
                        }
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .overlay(alignment: .bottom) { chips(block?.tucked ?? []) }
            .overlay(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    if let open { tag(open.end) }
                    knob(visible: block?.live == true)
                    grabZone
                }
            }
    }

    private func card(live: Bool, pinned: Bool) -> some View {
        let dark = colorScheme == .dark
        let fill = live ? (dark ? 0.28 : 0.18) : (dark ? 0.22 : 0.12)
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(event.tint.opacity(fill))
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(Theme.ink)
                    .frame(height: 2.5)
                    .padding(.horizontal, 12)
                    .opacity(pinned ? 0.85 : 0)
                    .animation(.easeOut(duration: 0.12), value: pinned)
            }
            .shadow(color: event.tint.opacity(live ? 0.18 : 0), radius: 9, y: 6)
            .padding(.leading, CalendarMetrics.time + 8)
    }

    private func knob(visible: Bool) -> some View {
        Circle()
            .fill(.white)
            .overlay { Circle().strokeBorder(event.tint, lineWidth: 2.5) }
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            .scaleEffect(visible || reduceMotion ? 1 : 0.6)
            .opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: visible)
            .offset(x: Self.knob.x - 6, y: 6 - Self.knob.y)
            .accessibilityHidden(true)
    }

    private func tag(_ end: Date) -> some View {
        let parts = CalendarClock.parts(end, calendar: day.calendar)
        let time = Text(parts.time).font(.system(size: 13, weight: .bold)).monospacedDigit()
            .foregroundStyle(CalendarMetrics.ink(accent))
        let meridiem = Text(parts.meridiem.map { " " + $0 } ?? "").font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.ink)
        return Text("\(time)\(meridiem)")
            .contentTransition(.identity)
            .lineLimit(1)
            .fixedSize()
            .padding(.vertical, 3)
            .frame(minWidth: CalendarMetrics.time, alignment: .leading)
            .background(Theme.sidebarBackground)
            .offset(y: 10.5 - Self.knob.y)
        .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.25))))
        .accessibilityHidden(true)
    }

    private func chips(_ moves: [CalendarStretchMove]) -> some View {
        VStack(spacing: 6) {
            ForEach(moves, id: \.event.id) { move in
                CalendarStretchChip(move: move, calendar: day.calendar)
                    .matchedGeometryEffect(id: (feed.landing == nil || reduceMotion ? "tuck:" : "stretch:") + move.event.id,
                                           in: namespace)
                    .transition(.identity)
            }
        }
        .padding(.leading, CalendarMetrics.content - 4)
        .padding(.trailing, 8)
        .padding(.bottom, 14)
        .transaction { if feed.landing == nil { $0.animation = nil } }
    }

    private var grabZone: some View {
        Color.clear
            .frame(width: 44, height: 28)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { value in
                        if feed.stretch.draft?.event.id != event.id { feed.send(.press(event, day)) }
                        guard feed.stretch.draft?.event.id == event.id else { return }
                        feed.send(.drag(value.translation.height, at: .now))
                    }
                    .onEnded { _ in
                        guard feed.stretch.draft?.event.id == event.id else { return }
                        feed.send(.release(at: .now, id: UUID()))
                    })
            .onChange(of: dragging) { _, active in
                if !active, feed.stretch.draft?.event.id == event.id { feed.send(.cancel) }
            }
            .onDisappear {
                if feed.stretch.draft?.event.id == event.id { feed.send(.cancel) }
            }
            .excludesSidebarPan("calendar-stretch-" + event.id)
            .offset(x: Self.knob.x - 22, y: 14 - Self.knob.y)
            .accessibilityHidden(true)
    }
}

struct CalendarStretchChip: View {
    let move: CalendarStretchMove
    let calendar: Calendar

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 8) {
            Capsule().fill(move.event.tint).frame(width: 3, height: 16)
            Text(move.event.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 6)
            Image(systemName: "arrow.turn.down.right").font(.system(size: 11, weight: .semibold))
            Text(CalendarClock.short(move.to.start, calendar: calendar))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
        }
        .foregroundStyle(Theme.inkSecondary)
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Theme.surface, in: shape)
        .overlay { shape.strokeBorder(Theme.inkSecondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(move.event.title), moves to \(CalendarClock.short(move.to.start, calendar: calendar))")
        .accessibilityIdentifier("calendar-stretch-chip-" + move.event.id)
    }
}

struct CalendarStretchLock: View {
    let locked: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.ink)
            .padding(.top, 12)
            .padding(.trailing, 16)
            .offset(y: locked && !reduceMotion ? 2 : 0)
            .opacity(locked ? 1 : 0)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: locked)
            .accessibilityLabel("Can't move")
            .accessibilityHidden(!locked)
    }
}
