import SwiftUI
import NookCore

/// The black shape that grows out of the notch.
struct NotchShape: Shape {
    var ear: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(ear, bottomRadius) }
        set { ear = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let e = min(ear, rect.width / 4)
        let b = min(bottomRadius, (rect.height - e) / 2, (rect.width - 2 * e) / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + e, y: rect.minY + e), control: CGPoint(x: rect.minX + e, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + e, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + e + b, y: rect.maxY), control: CGPoint(x: rect.minX + e, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - e - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - e, y: rect.maxY - b), control: CGPoint(x: rect.maxX - e, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - e, y: rect.minY + e))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - e, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct NotchRootView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var chat: ChatModel
    @ObservedObject var state: NotchViewState

    private var notchSize: CGSize { state.geometry.notchRect.size }

    private var openSize: CGSize {
        NotchSizes.open(mode: model.mode, chatKind: model.chatKind, hasSessions: !model.sessions.isEmpty,
                        hasPermission: !model.permissions.isEmpty)
    }

    private var shapeSize: CGSize {
        if state.isOpen { return openSize }
        if state.peeking { return NotchSizes.peek(notch: notchSize) }
        let ear = NotchSizes.collapsedEar * 2
        switch model.collapsed {
        case .none: return CGSize(width: notchSize.width + ear, height: notchSize.height)
        // One wing, on the left: little Claude sits right of the notch.
        case .activity: return CGSize(width: notchSize.width + ear + NotchSizes.wing, height: notchSize.height)
        default: return CGSize(width: notchSize.width + ear + NotchSizes.wing * 2, height: notchSize.height)
        }
    }

    /// Keeps the one-winged live activity attached to the notch's right edge.
    private var shapeOffset: CGFloat {
        if !state.isOpen && !state.peeking && model.collapsed == .activity { return -NotchSizes.wing / 2 }
        return 0
    }

    private var showShape: Bool { state.isOpen || state.peeking || model.collapsed != .none }

    /// The shadow is costly to redraw while a file is being dragged around.
    private var showShadow: Bool { state.isOpen && !state.dragActive && !state.openedByDrag }

    var body: some View {
        ZStack(alignment: .top) {
            NotchShape(ear: state.isOpen ? NotchSizes.ear : (state.peeking ? NotchSizes.ear * 0.8 : NotchSizes.collapsedEar),
                       bottomRadius: state.isOpen ? 26 : (state.peeking ? 16 : 10))
                .fill(Color.black)
                .frame(width: shapeSize.width, height: shapeSize.height)
                .shadow(color: .black.opacity(showShadow ? 0.45 : 0), radius: showShadow ? 16 : 0, y: showShadow ? 8 : 0)
                .offset(x: shapeOffset)
                .opacity(showShape ? 1 : 0)

            if state.isOpen && !model.permissions.isEmpty {
                PermissionView(model: model, notchSize: notchSize)
                    .frame(width: openSize.width - NotchSizes.ear * 2, height: openSize.height)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
                                            removal: .opacity.animation(.easeIn(duration: 0.08))))
            } else if state.isOpen {
                ExpandedNotch(model: model, chat: chat, state: state, notchSize: notchSize)
                    .frame(width: openSize.width - NotchSizes.ear * 2, height: openSize.height)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
                                            removal: .opacity.animation(.easeIn(duration: 0.08))))
            } else if state.peeking {
                NotchPeek(model: model, chat: chat, notchSize: notchSize)
                    .frame(width: shapeSize.width - NotchSizes.ear * 2, height: shapeSize.height)
                    .contentShape(Rectangle())
                    .onTapGesture { state.onPeekClick?() }
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.05)),
                                            removal: .opacity.animation(.easeIn(duration: 0.06))))
            } else if model.collapsed != .none {
                CollapsedActivity(model: model, content: model.collapsed, notchWidth: notchSize.width)
                    .frame(width: shapeSize.width - NotchSizes.collapsedEar * 2, height: notchSize.height)
                    .offset(x: shapeOffset)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: state.isOpen)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: state.peeking)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.mode)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.chatKind)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.collapsed)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.sessions.isEmpty)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.permissions.isEmpty)
        .preferredColorScheme(.dark)
    }
}

/// The one-line preview under the camera while you hover the closed notch. Click to open.
private struct NotchPeek: View {
    @ObservedObject var model: AppModel
    @ObservedObject var chat: ChatModel
    let notchSize: CGSize

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchSize.height)
            Group {
                switch model.mode {
                case .claude:
                    claudeLine
                case .box:
                    PeekBoxLine(calendar: model.calendar, stats: model.stats)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 4)
        }
    }

    private var claudeLine: some View {
        HStack(spacing: 6) {
            SparkShape().fill(ClaudeTheme.orange).frame(width: 11, height: 11)
            if let line = lastReply {
                Text(line)
                    .font(ClaudeTheme.sans(11))
                    .foregroundStyle(ClaudeTheme.cream)
            } else {
                Text("Ask Claude…")
                    .font(ClaudeTheme.sans(11, weight: .medium))
                    .foregroundStyle(ClaudeTheme.secondary)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// First line of Claude's last answer (CLI chat only; claude.ai keeps its own history).
    private var lastReply: String? {
        guard model.chatKind == .code,
              let message = chat.messages.last(where: { $0.role == .assistant && !$0.text.isEmpty }) else { return nil }
        let line = message.text
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return nil }
        return String(line.prefix(140))
    }
}

/// Next event and CPU, for the peek in Box mode.
private struct PeekBoxLine: View {
    @ObservedObject var calendar: CalendarModel
    @ObservedObject var stats: SystemStatsMonitor

    var body: some View {
        HStack(spacing: 6) {
            if let event = calendar.events.first {
                RoundedRectangle(cornerRadius: 1.5).fill(event.color).frame(width: 3, height: 12)
                Text(event.title)
                    .font(ClaudeTheme.sans(11, weight: .medium))
                    .foregroundStyle(ClaudeTheme.cream)
                    .layoutPriority(-1)
                Text(timeText(event))
                    .font(ClaudeTheme.sans(10))
                    .monospacedDigit()
                    .foregroundStyle(ClaudeTheme.secondary)
            } else {
                Image(systemName: "calendar")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.orange)
                Text(calendar.hasEventSource ? "Nothing else today" : "Box")
                    .font(ClaudeTheme.sans(11, weight: .medium))
                    .foregroundStyle(ClaudeTheme.secondary)
            }
            Spacer(minLength: 8)
            Text("CPU \(Int((stats.cpu * 100).rounded()))%")
                .font(ClaudeTheme.sans(10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(ClaudeTheme.secondary)
                .fixedSize()
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .onAppear {
            stats.start()
            calendar.reload()
        }
        .onDisappear { stats.stop() }
    }

    private func timeText(_ event: CalendarModel.Event) -> String {
        if event.allDay { return "All day" }
        if event.start <= Date() { return "Now" }
        let time = event.start.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(event.start) ? time : "Tomorrow " + time
    }
}

/// The open notch: mode switch at the top, chat or box below.
private struct ExpandedNotch: View {
    @ObservedObject var model: AppModel
    @ObservedObject var chat: ChatModel
    @ObservedObject var state: NotchViewState
    let notchSize: CGSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ModeToggle(mode: $model.mode)
                    .padding(.leading, 10)
                Spacer(minLength: notchSize.width + 12)
                HStack(spacing: 4) {
                    if model.mode == .claude && !chat.messages.isEmpty {
                        TopButton(systemImage: "square.and.pencil", help: "New chat") { chat.newChat() }
                    }
                    TopButton(systemImage: "gearshape", help: "Settings") { SettingsWindowController.shared.show() }
                }
                .padding(.trailing, 10)
            }
            .frame(height: max(notchSize.height, 30))

            Group {
                switch model.mode {
                case .claude:
                    ChatView(chat: chat, state: state)
                case .box:
                    BoxView(model: model, state: state)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct TopButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hovering ? ClaudeTheme.cream : ClaudeTheme.secondary)
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? ClaudeTheme.cardHigh : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// "Claude | Box" switch at the very top of the notch.
struct ModeToggle: View {
    @Binding var mode: NookMode
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            segment(.claude, title: "Claude") {
                SparkShape().frame(width: 10, height: 10)
            }
            segment(.box, title: "Box") {
                Image(systemName: "square.grid.2x2.fill").font(.system(size: 8.5, weight: .semibold))
            }
        }
        .padding(2)
        .background(Capsule().fill(ClaudeTheme.card))
        .overlay(Capsule().stroke(ClaudeTheme.stroke))
    }

    private func segment<Icon: View>(_ value: NookMode, title: String, @ViewBuilder icon: () -> Icon) -> some View {
        let selected = mode == value
        return Button {
            mode = value
        } label: {
            HStack(spacing: 4) {
                icon()
                Text(title).font(ClaudeTheme.sans(10.5, weight: .semibold))
            }
            .foregroundStyle(selected ? ClaudeTheme.ink : ClaudeTheme.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
                if selected {
                    Capsule().fill(ClaudeTheme.orange).matchedGeometryEffect(id: "pill", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// What the closed notch shows on either side of the camera.
private struct CollapsedActivity: View {
    @ObservedObject var model: AppModel
    let content: CollapsedContent
    let notchWidth: CGFloat
    @AppStorage(SettingsKey.mascotEnabled) private var mascotEnabled = true

    var body: some View {
        if content == .activity {
            // Left wing only, no text: the big mascot works right next to the notch.
            HStack(spacing: 0) {
                leading
                    .frame(width: NotchSizes.wing, alignment: .center)
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 0) {
                leading
                    .frame(width: NotchSizes.wing, alignment: .center)
                Spacer(minLength: notchWidth)
                trailing
                    .frame(width: NotchSizes.wing, alignment: .center)
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder private var leading: some View {
        switch content {
        case .hud(let hud):
            Image(systemName: hudIcon(hud))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ClaudeTheme.cream)
        case .charging:
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill").foregroundStyle(ClaudeTheme.green)
                MiniClaude(pose: .wave, pixel: 1.2)
            }
            .font(.system(size: 11, weight: .bold))
        case .activity:
            if mascotEnabled {
                // Only one Claude at a time: the mascot is the character, the notch shows the spark.
                ActivitySpark(waiting: model.activity == .waiting)
            } else {
                MiniClaude(pose: model.activity == .waiting ? .wave : .type, pixel: 1.4)
            }
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder private var trailing: some View {
        switch content {
        case .hud(let hud):
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(ClaudeTheme.cardHigh)
                    Capsule().fill(ClaudeTheme.orange)
                        .frame(width: geo.size.width * CGFloat(hud.muted ? 0 : hud.value))
                }
            }
            .frame(width: 56, height: 5)
        case .charging:
            Text("\(model.battery.percent)%")
                .font(ClaudeTheme.sans(11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(ClaudeTheme.green)
        case .activity:
            EmptyView()
        case .none:
            EmptyView()
        }
    }

    private func hudIcon(_ hud: HUDEvent) -> String {
        switch hud.kind {
        case .brightness:
            return hud.value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .volume:
            if hud.muted || hud.value <= 0.001 { return "speaker.slash.fill" }
            return hud.value < 0.34 ? "speaker.wave.1.fill" : (hud.value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
        }
    }
}

/// The Claude spark in the live activity's wing: turns slowly while Claude works,
/// pulses faster and brighter when it needs you.
private struct ActivitySpark: View {
    let waiting: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let pulse = (sin(t * (waiting ? 6.0 : 2.4)) + 1) / 2
            ZStack {
                SparkShape().fill(ClaudeTheme.orange)
                SparkShape().fill(ClaudeTheme.orangeSoft).opacity(waiting ? pulse : pulse * 0.25)
            }
            .frame(width: 14, height: 14)
            .rotationEffect(.radians(waiting ? 0 : t * 0.8))
            .scaleEffect(waiting ? 0.88 + 0.24 * pulse : 0.94 + 0.08 * pulse)
            .shadow(color: ClaudeTheme.orange.opacity(waiting ? 0.35 + 0.5 * pulse : 0.25), radius: waiting ? 5 : 3)
        }
        .frame(width: 20, height: 20)
    }
}
