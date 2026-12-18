import SwiftUI
import UniformTypeIdentifiers
import NookCore

/// NotchNook-style widgets: calendar, system stats, AirDrop, focus timer, Claude Code sessions.
struct BoxView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var state: NotchViewState
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                CalendarCard(calendar: model.calendar)
                    .frame(width: 236)
                StatsCard(stats: model.stats, battery: model.battery)
                    .frame(width: 150)
                VStack(spacing: 8) {
                    AirDropCard(active: dropTargeted || state.dragActive) { model.pickFilesForAirDrop() }
                    FocusCard(model: model)
                    ClipboardButton { model.askAboutClipboard() }
                }
            }
            if !model.sessions.isEmpty {
                SessionsStrip(sessions: model.sessions)
                    .frame(height: 26)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            loadURLs(providers) { model.airDrop($0) }
            return true
        }
        .onAppear {
            model.stats.start()
            model.calendar.reload()
        }
        .onDisappear { model.stats.stop() }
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

private struct CalendarCard: View {
    @ObservedObject var calendar: CalendarModel

    var body: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                WeekStrip()
                if calendar.needsAccess {
                    Spacer(minLength: 0)
                    VStack(spacing: 6) {
                        Image(systemName: "calendar.badge.plus").font(.system(size: 18)).foregroundStyle(ClaudeTheme.orange)
                        Text("Show your events and reminders here")
                            .font(ClaudeTheme.sans(10.5)).foregroundStyle(ClaudeTheme.secondary)
                            .multilineTextAlignment(.center)
                        Button("Connect Calendar") { calendar.requestAccess() }
                            .buttonStyle(PillButtonStyle())
                    }
                    .frame(maxWidth: .infinity)
                    Spacer(minLength: 0)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 5) {
                            if calendar.canReadEvents {
                                if calendar.events.isEmpty {
                                    Text("Nothing else today").font(ClaudeTheme.sans(10.5)).foregroundStyle(ClaudeTheme.tertiary)
                                } else {
                                    ForEach(calendar.events.prefix(4)) { EventRow(event: $0) }
                                }
                            }
                            if calendar.canReadReminders && !calendar.reminders.isEmpty {
                                CardTitle(text: "Reminders", systemImage: "checklist").padding(.top, 4)
                                ForEach(calendar.reminders.prefix(4)) { reminder in
                                    ReminderRow(reminder: reminder) { calendar.complete(reminder) }
                                }
                            }
                            if !calendar.canReadEvents && !calendar.canReadReminders {
                                Text("Calendar access is off. Turn it on in System Settings → Privacy & Security.")
                                    .font(ClaudeTheme.sans(10)).foregroundStyle(ClaudeTheme.tertiary)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct WeekStrip: View {
    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today)
        let offset = (weekday - cal.firstWeekday + 7) % 7
        let start = cal.date(byAdding: .day, value: -offset, to: today) ?? today
        let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: start) }
        let symbols = cal.veryShortWeekdaySymbols

        return VStack(alignment: .leading, spacing: 5) {
            Text(today.formatted(.dateTime.month(.wide).day()))
                .font(ClaudeTheme.serif(14, weight: .medium))
                .foregroundStyle(ClaudeTheme.cream)
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    let isToday = cal.isDate(day, inSameDayAs: today)
                    VStack(spacing: 2) {
                        Text(symbols[cal.component(.weekday, from: day) - 1])
                            .font(ClaudeTheme.sans(8.5, weight: .medium))
                            .foregroundStyle(ClaudeTheme.tertiary)
                        Text("\(cal.component(.day, from: day))")
                            .font(ClaudeTheme.sans(10.5, weight: isToday ? .bold : .regular))
                            .foregroundStyle(isToday ? ClaudeTheme.ink : ClaudeTheme.cream)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(isToday ? ClaudeTheme.orange : .clear))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

private struct EventRow: View {
    let event: CalendarModel.Event

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(event.color).frame(width: 3, height: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text(event.title).font(ClaudeTheme.sans(11, weight: .medium)).foregroundStyle(ClaudeTheme.cream).lineLimit(1)
                Text(timeText).font(ClaudeTheme.sans(9.5)).foregroundStyle(ClaudeTheme.secondary)
            }
        }
    }

    private var timeText: String {
        if event.allDay { return "All day" }
        let dayPrefix = Calendar.current.isDateInToday(event.start) ? "" : "Tomorrow "
        if event.start <= Date() { return "Now · until \(event.end.formatted(date: .omitted, time: .shortened))" }
        return dayPrefix + event.start.formatted(date: .omitted, time: .shortened)
            + "–" + event.end.formatted(date: .omitted, time: .shortened)
    }
}

private struct ReminderRow: View {
    let reminder: CalendarModel.Reminder
    let complete: () -> Void
    @State private var done = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                done = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { complete() }
            } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11))
                    .foregroundStyle(done ? ClaudeTheme.orange : reminder.color)
            }
            .buttonStyle(.plain)
            Text(reminder.title)
                .font(ClaudeTheme.sans(11))
                .foregroundStyle(ClaudeTheme.cream.opacity(done ? 0.4 : 1))
                .strikethrough(done)
                .lineLimit(1)
        }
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

private struct FocusCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let focus = model.focus
        Button { model.toggleFocus() } label: {
            HStack(spacing: 8) {
                Image(systemName: focus.phase == .off ? "timer" : (focus.phase == .focus ? "stop.circle.fill" : "cup.and.saucer.fill"))
                    .font(.system(size: 14))
                    .foregroundStyle(ClaudeTheme.orange)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title(focus)).font(ClaudeTheme.sans(11, weight: .semibold)).foregroundStyle(ClaudeTheme.cream)
                    Text(subtitle(focus)).font(ClaudeTheme.sans(9.5)).monospacedDigit().foregroundStyle(ClaudeTheme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(focus.phase == .off ? "25 minutes of focus, Claude works with you" : "Stop the timer")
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
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                SparkShape().fill(ClaudeTheme.orange).frame(width: 11, height: 11)
                Text("Ask about clipboard").font(ClaudeTheme.sans(10.5, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(ClaudeTheme.cream)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? ClaudeTheme.cardHigh : ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open the chat with what's on your clipboard")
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
