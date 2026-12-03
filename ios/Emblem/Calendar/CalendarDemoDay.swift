#if DEBUG
import EventKit

@MainActor
enum CalendarDemoDay {
    static let title = "Emblem Demo"

    static func seed(_ feed: CalendarAgendaFeed) async {
        let store = feed.device.store
        guard await feed.device.requestEvents() else { return }
        for stale in store.calendars(for: .event) where stale.title == title {
            try? store.removeCalendar(stale, commit: true)
        }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = title
        calendar.cgColor = CGColor(red: 0, green: 0.447, blue: 0.698, alpha: 1)
        calendar.source = store.sources.first { $0.sourceType == .local } ?? store.defaultCalendarForNewEvents?.source
        guard calendar.source != nil, (try? store.saveCalendar(calendar, commit: true)) != nil else { return }
        let day = Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now)
        let meetings = [
            ("Standup", 9 * 60, 30), ("Thesis draft", 10 * 60, 60), ("Vendor call", 11 * 60 + 30, 30),
            ("1:1 with Priya", 12 * 60, 30), ("Lunch with Ana", 13 * 60, 60),
        ]
        for (name, minute, length) in meetings {
            let event = EKEvent(eventStore: store)
            event.title = name
            event.calendar = calendar
            event.startDate = day.addingTimeInterval(Double(minute * 60))
            event.endDate = event.startDate.addingTimeInterval(Double(length * 60))
            try? store.save(event, span: .thisEvent, commit: false)
        }
        try? store.commit()
        feed.invalidate()
    }
}
#endif
