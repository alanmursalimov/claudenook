import EventKit
import SwiftUI

/// Today's events and open reminders, through EventKit.
final class CalendarModel: ObservableObject {
    struct Event: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool
        let color: Color
    }

    struct Reminder: Identifiable, Equatable {
        let id: String
        let title: String
        let due: Date?
        let color: Color
    }

    @Published private(set) var events: [Event] = []
    @Published private(set) var reminders: [Reminder] = []
    @Published private(set) var eventAccess = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var reminderAccess = EKEventStore.authorizationStatus(for: .reminder)

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    var canReadEvents: Bool { eventAccess == .fullAccess }
    var canReadReminders: Bool { reminderAccess == .fullAccess }
    var needsAccess: Bool {
        eventAccess == .notDetermined || reminderAccess == .notDetermined
    }

    func requestAccess() {
        Task { @MainActor in
            _ = try? await store.requestFullAccessToEvents()
            _ = try? await store.requestFullAccessToReminders()
            self.refreshStatus()
            self.reload()
        }
    }

    func refreshStatus() {
        eventAccess = EKEventStore.authorizationStatus(for: .event)
        reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
    }

    func reload() {
        refreshStatus()
        if canReadEvents {
            let start = Calendar.current.startOfDay(for: Date())
            let end = Calendar.current.date(byAdding: .day, value: 2, to: start) ?? start.addingTimeInterval(172_800)
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            let now = Date()
            events = store.events(matching: predicate)
                .filter { $0.endDate > now }
                .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
                .prefix(8)
                .map { Event(id: $0.calendarItemIdentifier + "\($0.startDate.timeIntervalSince1970)",
                             title: $0.title ?? "Untitled", start: $0.startDate, end: $0.endDate,
                             allDay: $0.isAllDay, color: Color(cgColor: $0.calendar.cgColor)) }
        } else {
            events = []
        }

        if canReadReminders {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            store.fetchReminders(matching: predicate) { [weak self] found in
                let items = (found ?? [])
                    .sorted { ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture) }
                    .prefix(8)
                    .map { Reminder(id: $0.calendarItemIdentifier, title: $0.title ?? "Untitled",
                                    due: $0.dueDateComponents?.date, color: Color(cgColor: $0.calendar.cgColor)) }
                DispatchQueue.main.async { self?.reminders = Array(items) }
            }
        } else {
            reminders = []
        }
    }

    func complete(_ reminder: Reminder) {
        guard let item = store.calendarItem(withIdentifier: reminder.id) as? EKReminder else { return }
        item.isCompleted = true
        try? store.save(item, commit: true)
        reminders.removeAll { $0.id == reminder.id }
    }
}
