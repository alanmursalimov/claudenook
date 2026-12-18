import AppKit
import EventKit
import SwiftUI

/// This week's events (EventKit and Google Calendar) and open reminders.
final class CalendarModel: ObservableObject {
    struct Event: Identifiable, Equatable {
        enum Source: Equatable { case eventKit, google }

        let id: String
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool
        let color: Color
        var source: Source = .eventKit
        /// Google: the event's page; EventKit: Calendar.app at this event.
        var link: URL?
    }

    struct Reminder: Identifiable, Equatable {
        let id: String
        let title: String
        let due: Date?
        let color: Color
    }

    /// The displayed week (normally this one), both sources, sorted by start.
    @Published private(set) var weekEvents: [Event] = []
    /// Not ended yet, today and tomorrow: today's first (all-day before timed), then tomorrow's.
    @Published private(set) var events: [Event] = []
    @Published private(set) var reminders: [Reminder] = []
    @Published private(set) var eventAccess = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var reminderAccess = EKEventStore.authorizationStatus(for: .reminder)

    enum SourceFilter: String, CaseIterable {
        case all, apple, google

        var title: String {
            switch self {
            case .all: return "All"
            case .apple: return "Apple"
            case .google: return "Google"
            }
        }
    }

    /// Which calendars the card shows; only matters when both kinds are connected.
    @Published var sourceFilter: SourceFilter = SourceFilter(
        rawValue: UserDefaults.standard.string(forKey: SettingsKey.calendarSource) ?? "") ?? .all {
        didSet {
            UserDefaults.standard.set(sourceFilter.rawValue, forKey: SettingsKey.calendarSource)
            publishEvents()
        }
    }

    /// Both Mac calendars and Google are connected, so switching makes sense.
    var canSwitchSource: Bool { canReadEvents && google.isConnected }

    let google = GoogleCalendar()

    private let store = EKEventStore()
    /// `events(matching:)` is synchronous and can be slow; it never runs on main.
    private let queue = DispatchQueue(label: "claudenook.calendar", qos: .userInitiated)
    private var observer: NSObjectProtocol?
    private var googleTimer: Timer?
    private var eventKitEvents: [Event] = []
    private var googleEvents: [Event] = []
    private var eventKitGeneration = 0
    private var googleLoading = false
    private var googleFetched: (at: Date, week: Date)?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            self?.reload(googleMaxAge: 300)
        }
        google.onConnectionChange = { [weak self] in
            self?.googleFetched = nil
            self?.reloadGoogle(maxAge: 0)
        }
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in self?.reloadGoogle(maxAge: 240) }
        RunLoop.main.add(timer, forMode: .common)
        googleTimer = timer
    }

    var canReadEvents: Bool { eventAccess == .fullAccess }
    var canReadReminders: Bool { reminderAccess == .fullAccess }
    var needsAccess: Bool {
        eventAccess == .notDetermined || reminderAccess == .notDetermined
    }
    /// Mac calendars or Google: something can fill the events list.
    var hasEventSource: Bool { canReadEvents || google.isConnected }

    /// Start of this week (your first weekday) to seven days later.
    static func currentWeek(_ now: Date = Date()) -> DateInterval {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let offset = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -offset, to: today) ?? today
        let end = cal.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
        return DateInterval(start: start, end: end)
    }

    /// The week the Box shows (swipe or pick a month to change it).
    @Published private(set) var displayedWeek = CalendarModel.currentWeek()

    var isShowingCurrentWeek: Bool { displayedWeek.start == Self.currentWeek().start }

    /// Shows the week that contains `day`.
    func showWeek(containing day: Date) {
        let week = Self.currentWeek(day)
        guard week.start != displayedWeek.start else { return }
        displayedWeek = week
        reload(googleMaxAge: 120)
    }

    func shiftWeek(by weeks: Int) {
        let day = Calendar.current.date(byAdding: .day, value: 7 * weeks, to: displayedWeek.start) ?? displayedWeek.start
        showWeek(containing: day)
    }

    func resetToCurrentWeek() {
        showWeek(containing: Date())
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
        let events = EKEventStore.authorizationStatus(for: .event)
        let reminders = EKEventStore.authorizationStatus(for: .reminder)
        if events != eventAccess { eventAccess = events }
        if reminders != reminderAccess { reminderAccess = reminders }
    }

    /// Refetches everything off the main thread. Google is asked again when its data is older than `googleMaxAge`.
    func reload(googleMaxAge: TimeInterval = 60) {
        refreshStatus()
        let week = displayedWeek

        if canReadEvents {
            eventKitGeneration += 1
            let generation = eventKitGeneration
            let store = self.store
            queue.async { [weak self] in
                let predicate = store.predicateForEvents(withStart: week.start, end: week.end, calendars: nil)
                let found = store.events(matching: predicate).map(CalendarModel.event(from:))
                DispatchQueue.main.async {
                    guard let self, generation == self.eventKitGeneration else { return }
                    self.eventKitEvents = found
                    self.publishEvents()
                }
            }
        } else if !eventKitEvents.isEmpty {
            eventKitEvents = []
            publishEvents()
        }

        reloadGoogle(maxAge: googleMaxAge)

        if canReadReminders {
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            store.fetchReminders(matching: predicate) { [weak self] found in
                let items = (found ?? [])
                    .sorted { ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture) }
                    .prefix(30)
                    .map { Reminder(id: $0.calendarItemIdentifier, title: $0.title ?? "Untitled",
                                    due: $0.dueDateComponents?.date, color: Color(cgColor: $0.calendar.cgColor)) }
                let reminders = Array(items)
                DispatchQueue.main.async {
                    guard let self, self.reminders != reminders else { return }
                    self.reminders = reminders
                }
            }
        } else if !reminders.isEmpty {
            reminders = []
        }
    }

    private func reloadGoogle(maxAge: TimeInterval) {
        guard google.isConnected else {
            if !googleEvents.isEmpty {
                googleEvents = []
                publishEvents()
            }
            return
        }
        let week = displayedWeek
        if let fetched = googleFetched, fetched.week == week.start, Date().timeIntervalSince(fetched.at) < maxAge { return }
        guard !googleLoading else { return }
        googleLoading = true
        google.fetchEvents(in: week) { [weak self] found in
            guard let self else { return }
            self.googleLoading = false
            // You moved to another week while this was loading: fetch that one instead.
            guard week.start == self.displayedWeek.start else {
                self.reloadGoogle(maxAge: 0)
                return
            }
            guard let found else { return } // keep what we had; Settings shows the error
            self.googleFetched = (Date(), week.start)
            self.googleEvents = self.google.isConnected ? found : []
            self.publishEvents()
        }
    }

    private func publishEvents() {
        // A Google account added to macOS Calendar shows up in both; keep the EventKit copy.
        let key = { (event: Event) in "\(event.title)|\(event.start.timeIntervalSince1970)|\(event.end.timeIntervalSince1970)" }
        let eventKitKeys = Set(eventKitEvents.map(key))
        let chosen: [Event]
        switch canSwitchSource ? sourceFilter : .all {
        case .apple: chosen = eventKitEvents
        case .google: chosen = googleEvents
        case .all: chosen = eventKitEvents + googleEvents.filter { !eventKitKeys.contains(key($0)) }
        }
        let merged = chosen.sorted(by: CalendarModel.weekOrder)
        if merged != weekEvents { weekEvents = merged }
        // Today and tomorrow (the notch peek) only come from the current week's data.
        guard isShowingCurrentWeek else { return }

        let cal = Calendar.current
        let now = Date()
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
        let dayAfter = cal.date(byAdding: .day, value: 1, to: tomorrow) ?? tomorrow
        let rank = { (event: Event) -> (Int, Int, Date) in
            (event.start < tomorrow ? 0 : 1, event.allDay ? 0 : 1, event.start)
        }
        let upcoming = merged
            .filter { $0.end > now && $0.start < dayAfter }
            .sorted { rank($0) < rank($1) }
        if upcoming != events { events = upcoming }
    }

    private static func weekOrder(_ a: Event, _ b: Event) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.allDay != b.allDay { return a.allDay }
        return a.title < b.title
    }

    private static func event(from item: EKEvent) -> Event {
        var link: URL?
        if let identifier = item.eventIdentifier,
           let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) {
            link = URL(string: "ical://ekevent/\(encoded)?method=show&options=more")
        }
        return Event(id: item.calendarItemIdentifier + "\(item.startDate.timeIntervalSince1970)",
                     title: item.title ?? "Untitled", start: item.startDate, end: item.endDate,
                     allDay: item.isAllDay, color: Color(cgColor: item.calendar.cgColor),
                     source: .eventKit, link: link)
    }

    // MARK: Actions

    func open(_ event: Event) {
        if let link = event.link, NSWorkspace.shared.open(link) { return }
        Self.openApp("com.apple.iCal")
    }

    func openReminders() {
        Self.openApp("com.apple.reminders")
    }

    private static func openApp(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }

    func complete(_ reminder: Reminder) {
        guard let item = store.calendarItem(withIdentifier: reminder.id) as? EKReminder else { return }
        item.isCompleted = true
        try? store.save(item, commit: true)
        reminders.removeAll { $0.id == reminder.id }
    }
}
