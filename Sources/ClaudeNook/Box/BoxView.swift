import AppKit
import SwiftUI
import UniformTypeIdentifiers
import NookCore

/// NotchNook-style widgets in up to three columns, arranged the way you like (`BoxLayoutStore`),
/// with the running Claude Code sessions below.
struct BoxView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: NotchViewState
    @ObservedObject private var store = BoxLayoutStore.shared
    @State private var dropTargeted = false
    /// Files (not text or anything else) are being dragged over the notch.
    @State private var draggingFiles = false
    @State private var editing = false

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                if editing {
                    BoxEditView { setEditing(false) }.transition(.opacity)
                } else {
                    columns.transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.sessions.isEmpty {
                SessionsStrip(sessions: model.sessions)
                    .frame(height: 26)
            }
        }
        .overlay(alignment: .bottom) {
            // Sits in the free 12 pt below the cards, so it takes no room from them.
            if !editing {
                CustomizeButton { setEditing(true) }
                    .offset(y: CustomizeButton.height)
            }
        }
        .overlay {
            if showDropHint {
                DropHint().transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: showDropHint)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadURLs(providers) { model.airDrop($0) }
            return true
        }
        .onChange(of: state.dragActive, initial: true) { _, active in
            draggingFiles = active && Self.dragHasFiles
        }
    }

    private func setEditing(_ on: Bool) {
        withAnimation(.easeOut(duration: 0.15)) { editing = on }
    }

    // MARK: Cards

    private var columns: some View {
        let layout = store.layout
        return HStack(spacing: 8) {
            ForEach(layout.shownColumns, id: \.self) { index in
                let flexible = layout.isFlexible(index)
                column(layout.columns[index])
                    .frame(width: flexible ? nil : fixedWidth(layout.columns[index]))
                    .frame(maxWidth: flexible ? .infinity : nil)
            }
        }
    }

    private func fixedWidth(_ widgets: [BoxWidget]) -> CGFloat {
        widgets.first == .calendar ? 236 : 150
    }

    @ViewBuilder
    private func column(_ widgets: [BoxWidget]) -> some View {
        if widgets.count == 1, let widget = widgets.first {
            card(widget, size: .tall)
        } else {
            VStack(spacing: 8) {
                ForEach(widgets) { widget in
                    let height = stackedHeight(widget, in: widgets)
                    card(widget, size: .compact)
                        .frame(height: height)
                        .frame(maxHeight: height == nil ? .infinity : nil)
                }
            }
        }
    }

    /// Next to the AirDrop card, which looks good at any height, the two small cards stay small.
    /// Otherwise (nil) everything in the column is equally high.
    private func stackedHeight(_ widget: BoxWidget, in widgets: [BoxWidget]) -> CGFloat? {
        guard widgets.contains(.airdrop) else { return nil }
        switch widget {
        case .focus: return 40
        case .clipboard: return 28
        default: return nil
        }
    }

    @ViewBuilder
    private func card(_ widget: BoxWidget, size: BoxCardSize) -> some View {
        switch widget {
        case .calendar:
            CalendarCard(calendar: model.calendar)
                .onAppear { model.calendar.reload() }
                .onDisappear { model.calendar.resetToCurrentWeek() }
        case .system:
            // Only sampled while the card is there.
            StatsCard(stats: model.stats, battery: model.battery)
                .onAppear { model.stats.start() }
                .onDisappear { model.stats.stop() }
        case .airdrop:
            AirDropCard(active: dropTargeted || state.dragActive) { model.pickFilesForAirDrop() }
        case .focus:
            FocusCard(model: model, tall: size == .tall)
        case .clipboard:
            ClipboardButton(tall: size == .tall) { model.askAboutClipboard() }
        case .music, .weather, .notes, .worldClock, .apps, .clipboardHistory:
            BoxExtraWidgetView(widget: widget, size: size)
                // A text field would take the dropped file (as its path) instead of AirDrop.
                .disabled(draggingFiles)
        }
    }

    // MARK: Dropping files

    /// Without the AirDrop card nothing else says that you can drop files here.
    private var showDropHint: Bool {
        (dropTargeted || draggingFiles) && (editing || !store.layout.contains(.airdrop))
    }

    private static var dragHasFiles: Bool {
        NSPasteboard(name: .drag).types?.contains(.fileURL) ?? false
    }

    private func loadURLs(_ providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(urls) }
    }
}

// MARK: - Calendar & reminders

private enum CalendarSection { case events, reminders }

/// "All ·  · G": which calendars the card shows, when both Mac calendars and Google are connected.
private struct CalendarSourceToggle: View {
    @Binding var filter: CalendarModel.SourceFilter

    var body: some View {
        HStack(spacing: 1) {
            segment(.all) { Text("All").font(ClaudeTheme.sans(9, weight: .semibold)) }
            segment(.apple) { Image(systemName: "apple.logo").font(.system(size: 9, weight: .semibold)) }
            segment(.google) { Text("G").font(ClaudeTheme.sans(9.5, weight: .bold)) }
        }
        .padding(1.5)
        .background(Capsule().fill(ClaudeTheme.cardHigh))
    }

    private func segment<Label: View>(_ value: CalendarModel.SourceFilter, @ViewBuilder label: () -> Label) -> some View {
        let selected = filter == value
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { filter = value }
        } label: {
            label()
                .foregroundStyle(selected ? ClaudeTheme.ink : ClaudeTheme.secondary)
                .frame(minWidth: 16)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(selected ? ClaudeTheme.orange : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(value == .all ? "All calendars" : (value == .apple ? "Apple Calendar" : "Google Calendar"))
    }
}

/// Turns trackpad scroll events into "one week forward/back": about 50 pt sideways per gesture,
/// one step per gesture. Momentum scrolling and mostly vertical scrolls are ignored.
private final class SwipeTracker {
    private var travel: CGFloat = 0
    private var fired = false

    /// +1 (next week), -1 (previous week) or nil.
    func feed(_ event: NSEvent) -> Int? {
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return nil }
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            travel = 0
            fired = false
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            travel = 0
            fired = false
            return nil
        }
        guard !fired, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return nil }
        // Follow the fingers: natural scrolling already reports finger direction.
        travel += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        guard abs(travel) >= 50 else { return nil }
        fired = true
        // Fingers to the left bring in the next week, like turning a page.
        return travel < 0 ? 1 : -1
    }
}

/// Year with arrows and a grid of months; picking one jumps there.
private struct MonthPicker: View {
    let selected: Date
    let pick: (Date) -> Void
    @State private var year: Int

    init(selected: Date, pick: @escaping (Date) -> Void) {
        self.selected = selected
        self.pick = pick
        _year = State(initialValue: Calendar.current.component(.year, from: selected))
    }

    var body: some View {
        let cal = Calendar.current
        let now = Date()
        let thisYear = cal.component(.year, from: now)
        let thisMonth = cal.component(.month, from: now)
        let selectedYear = cal.component(.year, from: selected)
        let selectedMonth = cal.component(.month, from: selected)
        let names = cal.shortMonthSymbols

        VStack(spacing: 7) {
            HStack {
                arrow("chevron.left") { year -= 1 }
                Spacer()
                Text(String(year))
                    .font(ClaudeTheme.serif(13, weight: .medium))
                    .foregroundStyle(ClaudeTheme.cream)
                Spacer()
                arrow("chevron.right") { year += 1 }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 5) {
                ForEach(1...12, id: \.self) { month in
                    let isSelected = year == selectedYear && month == selectedMonth
                    let isNow = year == thisYear && month == thisMonth
                    Button {
                        let first = cal.date(from: DateComponents(year: year, month: month, day: 1)) ?? now
                        pick(isNow ? now : first)
                    } label: {
                        Text(names[month - 1])
                            .font(ClaudeTheme.sans(10.5, weight: isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? ClaudeTheme.ink : ClaudeTheme.cream)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? ClaudeTheme.orange : ClaudeTheme.cardHigh))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(isNow && !isSelected ? ClaudeTheme.orange : .clear, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func arrow(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(ClaudeTheme.secondary)
                .frame(width: 20, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(ClaudeTheme.cardHigh))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Week strip on top; below it events of the chosen day and reminders. Hovering one of them for a moment
/// lets it take over the card (the other shrinks to its title); leaving the card splits them again.
private struct CalendarCard: View {
    @ObservedObject var calendar: CalendarModel
    @ObservedObject private var google: GoogleCalendar
    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var expanded: CalendarSection?
    @State private var hoverTarget: CalendarSection?
    @State private var hoverWork: DispatchWorkItem?
    @State private var resetWork: DispatchWorkItem?
    @State private var pickingMonth = false
    /// Which way the last week change went, for the slide animation.
    @State private var swipeForward = true
    @State private var scrollMonitor: Any?
    @State private var swipe = SwipeTracker()

    init(calendar: CalendarModel) {
        _calendar = ObservedObject(wrappedValue: calendar)
        _google = ObservedObject(wrappedValue: calendar.google)
    }

    var body: some View {
        let week = calendar.displayedWeek
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                header
                if pickingMonth {
                    MonthPicker(selected: selectedDay) { day in pick(day) }
                        .transition(.opacity)
                } else {
                    WeekStrip(week: week, selected: $selectedDay, busyDays: busyDays(in: week))
                        .id(week.start)
                        .transition(.asymmetric(
                            insertion: .move(edge: swipeForward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: swipeForward ? .leading : .trailing).combined(with: .opacity)))
                    if showEvents || showReminders {
                        sections
                    } else {
                        connectPrompt
                    }
                }
            }
            .clipped()
        }
        .onHover { inside in
            if inside {
                resetWork?.cancel()
                resetWork = nil
                startSwipeMonitor()
            } else {
                scheduleReset()
                stopSwipeMonitor()
            }
        }
        .onDisappear { stopSwipeMonitor() }
        .onChange(of: selectedDay) { _, _ in
            if expanded == .reminders { setExpanded(nil) }
        }
    }

    private var showEvents: Bool { calendar.hasEventSource }
    private var showReminders: Bool { calendar.canReadReminders }
    private var isTodaySelected: Bool { Calendar.current.isDateInToday(selectedDay) }

    // MARK: Weeks and months

    /// Moves `weeks` weeks; the selected day keeps its weekday.
    private func shift(_ weeks: Int) {
        let cal = Calendar.current
        let day = cal.date(byAdding: .day, value: 7 * weeks, to: selectedDay) ?? selectedDay
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            swipeForward = weeks > 0
            selectedDay = day
            calendar.shiftWeek(by: weeks)
        }
    }

    private func pick(_ day: Date) {
        let cal = Calendar.current
        withAnimation(.easeOut(duration: 0.18)) {
            swipeForward = day >= selectedDay
            selectedDay = cal.startOfDay(for: day)
            calendar.showWeek(containing: day)
            pickingMonth = false
        }
    }

    /// Two-finger swipes on the trackpad flip weeks while the pointer is over the card.
    private func startSwipeMonitor() {
        guard scrollMonitor == nil else { return }
        let tracker = swipe
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            if let weeks = tracker.feed(event) {
                DispatchQueue.main.async { shift(weeks) }
            }
            return event
        }
    }

    private func stopSwipeMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { pickingMonth.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(pickingMonth
                         ? selectedDay.formatted(.dateTime.month(.wide).year())
                         : selectedDay.formatted(.dateTime.month(.wide).day()))
                        .font(ClaudeTheme.serif(14, weight: .medium))
                        .foregroundStyle(ClaudeTheme.cream)
                    Image(systemName: pickingMonth ? "chevron.up" : "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(ClaudeTheme.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Pick a month and year")
            if !calendar.canSwitchSource && !pickingMonth {
                Text(selectedDay.formatted(.dateTime.weekday(.wide)))
                    .font(ClaudeTheme.serif(12))
                    .foregroundStyle(ClaudeTheme.tertiary)
            }
            Spacer(minLength: 4)
            if calendar.canSwitchSource {
                CalendarSourceToggle(filter: $calendar.sourceFilter)
            }
            if !isTodaySelected || !calendar.isShowingCurrentWeek {
                Button {
                    pick(Date())
                } label: {
                    Text("Today")
                        .font(ClaudeTheme.sans(9.5, weight: .semibold))
                        .foregroundStyle(ClaudeTheme.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ClaudeTheme.orange.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }
        }
        .lineLimit(1)
    }

    // MARK: Sections

    private var sections: some View {
        let both = showEvents && showReminders
        return VStack(alignment: .leading, spacing: 5) {
            if showEvents { section(.events, both: both) }
            if both {
                Rectangle().fill(ClaudeTheme.stroke).frame(height: 1)
            }
            if showReminders { section(.reminders, both: both) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func section(_ kind: CalendarSection, both: Bool) -> some View {
        let collapsed = both && expanded != nil && expanded != kind
        let roomy = !both || expanded == kind
        return VStack(alignment: .leading, spacing: 3) {
            sectionHeader(kind, both: both)
            if !collapsed {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: roomy ? 2 : 0) {
                        switch kind {
                        case .events: eventRows(roomy: roomy)
                        case .reminders: reminderRows
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .transition(.opacity)
            }
        }
        .frame(maxHeight: collapsed ? nil : .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onHover { inside in
            if both { hover(kind, inside: inside) }
        }
    }

    private func sectionHeader(_ kind: CalendarSection, both: Bool) -> some View {
        let count = kind == .events ? dayEvents.count : calendar.reminders.count
        return HStack(spacing: 5) {
            switch kind {
            case .events: CardTitle(text: eventsTitle, systemImage: "calendar")
            case .reminders: CardTitle(text: "Reminders", systemImage: "checklist")
            }
            if count > 0 {
                Text("\(count)")
                    .font(ClaudeTheme.sans(8.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(ClaudeTheme.orange)
                    .padding(.horizontal, 4)
                    .background(Capsule().fill(ClaudeTheme.orange.opacity(0.14)))
            }
            Spacer(minLength: 0)
            if kind == .events && calendar.needsAccess {
                Button { calendar.requestAccess() } label: {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(ClaudeTheme.tertiary)
                }
                .buttonStyle(.plain)
                .help("Also show your Mac's calendars and reminders")
            }
            if both {
                Image(systemName: expanded == kind ? "chevron.down" : "chevron.up")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(ClaudeTheme.tertiary.opacity(expanded == nil ? 0.6 : 1))
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 13)
        .contentShape(Rectangle())
        .onTapGesture {
            if both { setExpanded(expanded == kind ? nil : kind) }
        }
    }

    private var eventsTitle: String {
        let cal = Calendar.current
        if cal.isDateInToday(selectedDay) { return "Today" }
        if cal.isDateInTomorrow(selectedDay) { return "Tomorrow" }
        if cal.isDateInYesterday(selectedDay) { return "Yesterday" }
        return selectedDay.formatted(.dateTime.weekday(.wide))
    }

    /// Events touching the selected day; for today only the ones not over yet. All-day first.
    private var dayEvents: [CalendarModel.Event] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: selectedDay)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let now = Date()
        let today = cal.isDateInToday(start)
        return calendar.weekEvents
            .filter { event in
                let overlaps = event.start < end && (event.end > start || (event.end <= event.start && event.start >= start))
                let over = event.end > event.start ? event.end <= now : event.start <= now
                return overlaps && (!today || event.allDay || !over)
            }
            .sorted { a, b in a.allDay != b.allDay ? a.allDay : a.start < b.start }
    }

    @ViewBuilder
    private func eventRows(roomy: Bool) -> some View {
        let events = dayEvents
        if events.isEmpty {
            Text(emptyEventsText)
                .font(ClaudeTheme.sans(10.5))
                .foregroundStyle(ClaudeTheme.tertiary)
                .padding(.horizontal, 4)
                .padding(.top, 1)
        } else {
            ForEach(events) { event in
                EventRow(event: event, day: selectedDay, roomy: roomy) { calendar.open(event) }
            }
        }
    }

    private var emptyEventsText: String {
        guard isTodaySelected else { return "No events" }
        let cal = Calendar.current
        return calendar.weekEvents.contains { cal.isDateInToday($0.start) } ? "Nothing else today" : "Nothing today"
    }

    @ViewBuilder
    private var reminderRows: some View {
        if calendar.reminders.isEmpty {
            Text("All done")
                .font(ClaudeTheme.sans(10.5))
                .foregroundStyle(ClaudeTheme.tertiary)
                .padding(.horizontal, 4)
                .padding(.top, 1)
        } else {
            ForEach(calendar.reminders) { reminder in
                ReminderRow(reminder: reminder, open: { calendar.openReminders() }) { calendar.complete(reminder) }
            }
        }
    }

    // MARK: Nothing connected

    private var connectPrompt: some View {
        VStack(spacing: 7) {
            Spacer(minLength: 0)
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 18))
                .foregroundStyle(ClaudeTheme.orange)
            Text(calendar.needsAccess
                 ? "Show your events and reminders here"
                 : "Calendar access is off. Allow it in System Settings → Privacy & Security, or use Google Calendar.")
                .font(ClaudeTheme.sans(10.5))
                .foregroundStyle(ClaudeTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                if calendar.needsAccess {
                    Button("Connect Calendar") { calendar.requestAccess() }
                        .buttonStyle(PillButtonStyle())
                }
                Button("Google…") { SettingsWindowController.shared.show() }
                    .buttonStyle(QuietPillButtonStyle())
                    .help("Sign in with Google in Settings")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Hover to expand

    private func hover(_ kind: CalendarSection, inside: Bool) {
        if inside {
            hoverWork?.cancel()
            hoverWork = nil
            hoverTarget = nil
            guard expanded != kind else { return }
            let work = DispatchWorkItem { setExpanded(kind) }
            hoverWork = work
            hoverTarget = kind
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        } else if hoverTarget == kind {
            hoverWork?.cancel()
            hoverWork = nil
            hoverTarget = nil
        }
    }

    private func setExpanded(_ kind: CalendarSection?) {
        hoverWork?.cancel()
        hoverWork = nil
        hoverTarget = nil
        guard expanded != kind else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { expanded = kind }
    }

    private func scheduleReset() {
        hoverWork?.cancel()
        hoverWork = nil
        hoverTarget = nil
        resetWork?.cancel()
        guard expanded != nil else { return }
        let work = DispatchWorkItem { setExpanded(nil) }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    /// Days of `week` with at least one event (for the dots).
    private func busyDays(in week: DateInterval) -> Set<Date> {
        let cal = Calendar.current
        var days = Set<Date>()
        for event in calendar.weekEvents {
            var day = max(cal.startOfDay(for: event.start), week.start)
            let end = min(max(event.end, event.start.addingTimeInterval(1)), week.end)
            while day < end {
                days.insert(day)
                guard let next = cal.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        return days
    }
}

private struct WeekStrip: View {
    let week: DateInterval
    @Binding var selected: Date
    let busyDays: Set<Date>

    var body: some View {
        let cal = Calendar.current
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: week.start) }
        return HStack(spacing: 0) {
            ForEach(days, id: \.self) { day in
                DayCell(day: day,
                        isToday: cal.isDateInToday(day),
                        isSelected: cal.isDate(day, inSameDayAs: selected),
                        hasEvents: busyDays.contains(day)) {
                    withAnimation(.easeOut(duration: 0.18)) { selected = day }
                }
            }
        }
    }
}

private struct DayCell: View {
    let day: Date
    let isToday: Bool
    let isSelected: Bool
    let hasEvents: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        let cal = Calendar.current
        let isPast = !isToday && day < Date()
        Button(action: select) {
            VStack(spacing: 2) {
                Text(cal.veryShortWeekdaySymbols[cal.component(.weekday, from: day) - 1])
                    .font(ClaudeTheme.sans(8.5, weight: .semibold))
                    .foregroundStyle(isToday ? ClaudeTheme.orange : ClaudeTheme.tertiary)
                Text("\(cal.component(.day, from: day))")
                    .font(ClaudeTheme.sans(10.5, weight: isSelected || isToday ? .bold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? ClaudeTheme.ink
                                     : (isToday ? ClaudeTheme.orange : (isPast ? ClaudeTheme.secondary : ClaudeTheme.cream)))
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(isSelected ? ClaudeTheme.orange : (hovering ? ClaudeTheme.cardHigh : Color.clear)))
                    .overlay(Circle().strokeBorder(ClaudeTheme.orange.opacity(isToday && !isSelected ? 0.75 : 0), lineWidth: 1.2))
                Circle()
                    .fill(ClaudeTheme.orange.opacity(isPast ? 0.5 : 0.9))
                    .frame(width: 3.5, height: 3.5)
                    .opacity(hasEvents ? 1 : 0)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
    }
}

/// One line in the split card, two lines (title, then times) when the events have the card to themselves.
private struct EventRow: View {
    let event: CalendarModel.Event
    let day: Date
    let roomy: Bool
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(event.color)
                    .frame(width: 3, height: roomy ? 24 : 12)
                if roomy {
                    VStack(alignment: .leading, spacing: 0) {
                        title
                        Text(timeText)
                            .font(ClaudeTheme.sans(9.5))
                            .monospacedDigit()
                            .foregroundStyle(isNow ? ClaudeTheme.orangeSoft : ClaudeTheme.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(shortTime)
                        .font(ClaudeTheme.sans(9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(isNow ? ClaudeTheme.orangeSoft : ClaudeTheme.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 34, alignment: .leading)
                    title
                }
                Spacer(minLength: 2)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(ClaudeTheme.tertiary)
                    .opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, roomy ? 3 : 2)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? ClaudeTheme.cardHigh : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(event.source == .google ? "Open in Google Calendar" : "Open in Calendar")
    }

    private var title: some View {
        Text(event.title)
            .font(ClaudeTheme.sans(11, weight: .medium))
            .foregroundStyle(ClaudeTheme.cream)
            .lineLimit(1)
    }

    private var isNow: Bool {
        let now = Date()
        return !event.allDay && event.start <= now && event.end > now
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private var dayBounds: (start: Date, end: Date) {
        let cal = Calendar.current
        let start = cal.startOfDay(for: day)
        return (start, cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400))
    }

    private var shortTime: String {
        if event.allDay || (event.start < dayBounds.start && event.end > dayBounds.end) { return "All day" }
        if isNow { return "Now" }
        if event.start < dayBounds.start { return "→" + time(event.end) }
        return time(event.start)
    }

    private var timeText: String {
        if event.allDay {
            let days = Calendar.current.dateComponents([.day], from: event.start, to: event.end).day ?? 1
            return days > 1 ? "All day · \(days) days" : "All day"
        }
        if isNow { return "Now · until \(time(event.end))" }
        switch (event.start < dayBounds.start, event.end > dayBounds.end) {
        case (true, true): return "All day"
        case (true, false): return "Until \(time(event.end))"
        case (false, true): return "From \(time(event.start))"
        default: return event.end > event.start ? "\(time(event.start)) – \(time(event.end))" : time(event.start)
        }
    }
}

private struct ReminderRow: View {
    let reminder: CalendarModel.Reminder
    let open: () -> Void
    let complete: () -> Void
    @State private var done = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                done = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { complete() }
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(done ? ClaudeTheme.orange : reminder.color)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Mark as done")
            Button(action: open) {
                HStack(spacing: 4) {
                    Text(reminder.title)
                        .font(ClaudeTheme.sans(11))
                        .foregroundStyle(ClaudeTheme.cream.opacity(done ? 0.4 : 1))
                        .strikethrough(done)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let due = reminder.due {
                        Text(dueText(due))
                            .font(ClaudeTheme.sans(9.5))
                            .monospacedDigit()
                            .foregroundStyle(isOverdue(due) ? ClaudeTheme.orange : ClaudeTheme.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open in Reminders")
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(hovering ? ClaudeTheme.cardHigh : Color.clear))
        .onHover { hovering = $0 }
    }

    private func isOverdue(_ due: Date) -> Bool {
        due < Calendar.current.startOfDay(for: Date())
    }

    private func dueText(_ due: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(due) { return "Today" }
        if cal.isDateInTomorrow(due) { return "Tomorrow" }
        if cal.isDateInYesterday(due) { return "Yesterday" }
        return due.formatted(.dateTime.month(.abbreviated).day())
    }
}

/// Secondary pill next to `PillButtonStyle`.
struct QuietPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ClaudeTheme.sans(10.5, weight: .semibold))
            .foregroundStyle(ClaudeTheme.cream)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(ClaudeTheme.cardHigh.opacity(configuration.isPressed ? 0.7 : 1)))
            .overlay(Capsule().stroke(ClaudeTheme.stroke))
    }
}

// MARK: - System stats

private struct StatsCard: View {
    @ObservedObject var stats: SystemStatsMonitor
    @ObservedObject var battery: BatteryMonitor

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                CardTitle(text: "System", systemImage: "cpu")
                StatRow(label: "CPU", value: stats.cpu, history: stats.cpuHistory,
                        text: "\(Int((stats.cpu * 100).rounded()))%")
                StatRow(label: "RAM", value: stats.memoryFraction, history: stats.memoryHistory,
                        text: Self.gigabytes(stats.memoryUsed))
                if let gpu = stats.gpu {
                    StatRow(label: "GPU", value: gpu, history: stats.gpuHistory, text: "\(Int((gpu * 100).rounded()))%")
                }
                Spacer(minLength: 0)
                if battery.hasBattery {
                    HStack(spacing: 5) {
                        Image(systemName: batteryIcon)
                            .font(.system(size: 12))
                            .foregroundStyle(battery.onAC ? ClaudeTheme.green : ClaudeTheme.cream)
                        Text("\(battery.percent)%")
                            .font(ClaudeTheme.sans(11, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(ClaudeTheme.cream)
                        Spacer(minLength: 0)
                        if let minutes = battery.minutesLeft {
                            Text(String(format: "%d:%02d", minutes / 60, minutes % 60))
                                .font(ClaudeTheme.sans(9.5)).monospacedDigit()
                                .foregroundStyle(ClaudeTheme.tertiary)
                                .help(battery.isCharging ? "Until full" : "Remaining")
                        }
                    }
                }
            }
        }
    }

    private var batteryIcon: String {
        if battery.isCharging || battery.onAC { return "battery.100percent.bolt" }
        switch battery.percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}

private struct StatRow: View {
    let label: String
    let value: Double
    let history: [Double]
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label).font(ClaudeTheme.sans(9.5, weight: .semibold)).foregroundStyle(ClaudeTheme.secondary)
                Spacer()
                Text(text).font(ClaudeTheme.sans(10, weight: .semibold)).monospacedDigit().foregroundStyle(ClaudeTheme.cream)
            }
            Sparkline(values: history)
                .frame(height: 12)
        }
    }
}

private struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { geo in
            let points = values.suffix(30)
            let step = geo.size.width / CGFloat(max(1, 29))
            let offset = geo.size.width - CGFloat(max(0, points.count - 1)) * step
            ZStack {
                Path { path in
                    for (i, v) in points.enumerated() {
                        let point = CGPoint(x: offset + CGFloat(i) * step, y: geo.size.height * (1 - CGFloat(v)))
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
                .stroke(ClaudeTheme.orange, style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
            }
            .background(Capsule().fill(Color.white.opacity(0.04)).frame(height: 2).frame(maxHeight: .infinity, alignment: .bottom))
        }
    }
}

// MARK: - AirDrop, focus, clipboard

private struct AirDropCard: View {
    let active: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 5) {
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(active ? ClaudeTheme.ink : ClaudeTheme.orange)
                    .symbolEffect(.pulse, isActive: active)
                Text(active ? "Drop to AirDrop" : "Drop files to AirDrop")
                    .font(ClaudeTheme.sans(10.5, weight: .medium))
                    .foregroundStyle(active ? ClaudeTheme.ink : ClaudeTheme.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(active ? ClaudeTheme.orange : ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(active ? Color.clear : ClaudeTheme.orange.opacity(0.35),
                              style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Drop files here, or click to choose files to AirDrop")
        .animation(.easeOut(duration: 0.15), value: active)
    }
}

/// Shown over the Box while files are dragged and the AirDrop card isn't there.
private struct DropHint: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.65))
            AirDropCard(active: true) {}
                .frame(width: 240, height: 96)
        }
        .allowsHitTesting(false)
    }
}

private struct FocusCard: View {
    @ObservedObject var model: AppModel
    /// The card has a column to itself.
    var tall = false

    var body: some View {
        let focus = model.focus
        Button { model.toggleFocus() } label: {
            Group {
                if tall { tallLabel(focus) } else { rowLabel(focus) }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(focus.phase == .off ? "25 minutes of focus, Claude works with you" : "Stop the timer")
    }

    private func rowLabel(_ focus: FocusTimer) -> some View {
        HStack(spacing: 8) {
            icon(focus, size: 14)
            VStack(alignment: .leading, spacing: 0) {
                Text(title(focus)).font(ClaudeTheme.sans(11, weight: .semibold)).foregroundStyle(ClaudeTheme.cream)
                Text(subtitle(focus)).font(ClaudeTheme.sans(9.5)).monospacedDigit().foregroundStyle(ClaudeTheme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func tallLabel(_ focus: FocusTimer) -> some View {
        VStack(spacing: 6) {
            icon(focus, size: 26)
            Text(title(focus)).font(ClaudeTheme.serif(14, weight: .medium)).foregroundStyle(ClaudeTheme.cream)
            Text(subtitle(focus)).font(ClaudeTheme.sans(10.5)).monospacedDigit().foregroundStyle(ClaudeTheme.secondary)
        }
        .multilineTextAlignment(.center)
    }

    private func icon(_ focus: FocusTimer, size: CGFloat) -> some View {
        Image(systemName: focus.phase == .off ? "timer" : (focus.phase == .focus ? "stop.circle.fill" : "cup.and.saucer.fill"))
            .font(.system(size: size))
            .foregroundStyle(ClaudeTheme.orange)
    }

    private func title(_ focus: FocusTimer) -> String {
        switch focus.phase {
        case .off: return "Focus with Claude"
        case .focus: return "Focusing"
        case .rest: return "Break: Claude naps"
        }
    }

    private func subtitle(_ focus: FocusTimer) -> String {
        switch focus.phase {
        case .off: return "25 min · 5 min break"
        default: return Elapsed.string(focus.remaining(at: Date())) + " left · round \(focus.completedRounds + 1)"
        }
    }
}

private struct ClipboardButton: View {
    /// The button has a column to itself.
    let tall: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if tall { tallLabel } else { rowLabel }
            }
            .foregroundStyle(ClaudeTheme.cream)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? ClaudeTheme.cardHigh : ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open the chat with what's on your clipboard")
    }

    private var rowLabel: some View {
        HStack(spacing: 6) {
            SparkShape().fill(ClaudeTheme.orange).frame(width: 11, height: 11)
            Text("Ask about clipboard").font(ClaudeTheme.sans(10.5, weight: .semibold))
            Spacer(minLength: 0)
            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold))
        }
    }

    private var tallLabel: some View {
        VStack(spacing: 6) {
            SparkShape().fill(ClaudeTheme.orange).frame(width: 26, height: 26)
            Text("Ask about clipboard").font(ClaudeTheme.serif(14, weight: .medium))
            Text("Opens the chat with what you copied")
                .font(ClaudeTheme.sans(10.5))
                .foregroundStyle(ClaudeTheme.secondary)
        }
        .multilineTextAlignment(.center)
    }
}

// MARK: - Claude Code sessions

private struct SessionsStrip: View {
    let sessions: [SessionInfo]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "terminal").font(.system(size: 10, weight: .semibold)).foregroundStyle(ClaudeTheme.tertiary)
                ForEach(sessions) { SessionChip(session: $0) }
            }
        }
    }
}

private struct SessionChip: View {
    let session: SessionInfo

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .phaseAnimator(session.state == .idle ? [1.0] : [0.4, 1.0]) { view, value in view.opacity(value) }
                    animation: { _ in .easeInOut(duration: 0.6) }
            Text(session.project).font(ClaudeTheme.sans(10.5, weight: .semibold)).foregroundStyle(ClaudeTheme.cream)
            if session.state != .idle {
                Text(session.detail ?? "Thinking").font(ClaudeTheme.sans(10)).foregroundStyle(ClaudeTheme.secondary)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Elapsed.string(context.date.timeIntervalSince(session.since)))
                        .font(ClaudeTheme.sans(9.5)).monospacedDigit().foregroundStyle(ClaudeTheme.tertiary)
                }
            } else {
                Text("idle").font(ClaudeTheme.sans(10)).foregroundStyle(ClaudeTheme.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Capsule().fill(ClaudeTheme.card))
        .overlay(Capsule().stroke(ClaudeTheme.stroke))
    }

    private var color: Color {
        switch session.state {
        case .waiting: return .yellow
        case .thinking: return ClaudeTheme.orange
        default: return ClaudeTheme.tertiary
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ClaudeTheme.sans(10.5, weight: .semibold))
            .foregroundStyle(ClaudeTheme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(ClaudeTheme.orange.opacity(configuration.isPressed ? 0.75 : 1)))
    }
}
