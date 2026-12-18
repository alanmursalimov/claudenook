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
        switch model.mode {
        case .claude:
            return NotchSizes.chat
        case .box:
            var size = NotchSizes.box
            if !model.sessions.isEmpty { size.height += NotchSizes.boxSessionsExtra }
            return size
        }
    }

    private var shapeSize: CGSize {
        if state.isOpen { return openSize }
        let ear = NotchSizes.ear * 0.6 * 2
        switch model.collapsed {
        case .none: return CGSize(width: notchSize.width + ear, height: notchSize.height)
        default: return CGSize(width: notchSize.width + ear + NotchSizes.wing * 2, height: notchSize.height)
        }
    }

    private var showShape: Bool { state.isOpen || model.collapsed != .none }

    var body: some View {
        ZStack(alignment: .top) {
            NotchShape(ear: state.isOpen ? NotchSizes.ear : NotchSizes.ear * 0.6,
                       bottomRadius: state.isOpen ? 26 : 10)
                .fill(Color.black)
                .frame(width: shapeSize.width, height: shapeSize.height)
                .shadow(color: .black.opacity(state.isOpen ? 0.45 : 0), radius: 16, y: 8)
                .opacity(showShape ? 1 : 0)

            if state.isOpen {
                ExpandedNotch(model: model, chat: chat, state: state, notchSize: notchSize)
                    .frame(width: openSize.width - NotchSizes.ear * 2, height: openSize.height)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.06)),
                                            removal: .opacity.animation(.easeIn(duration: 0.08))))
            } else if model.collapsed != .none {
                CollapsedActivity(model: model, content: model.collapsed, notchWidth: notchSize.width)
                    .frame(width: shapeSize.width - NotchSizes.ear * 1.2, height: notchSize.height)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: state.isOpen)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.mode)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: model.collapsed)
        .animation(.spring(response: 0.34, dampingFraction: 0.82), value: model.sessions.isEmpty)
        .preferredColorScheme(.dark)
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

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(width: NotchSizes.wing, alignment: .center)
            Spacer(minLength: notchWidth)
            trailing
                .frame(width: NotchSizes.wing, alignment: .center)
        }
        .padding(.horizontal, 2)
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
            MiniClaude(pose: model.activity == .waiting ? .wave : .type, pixel: 1.4)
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
            if model.activity == .waiting {
                Text("Needs you")
                    .font(ClaudeTheme.sans(10.5, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.orange)
                    .phaseAnimator([0.45, 1.0]) { view, opacity in view.opacity(opacity) } animation: { _ in .easeInOut(duration: 0.7) }
            } else {
                VStack(alignment: .center, spacing: 0) {
                    Text(model.activityDetail ?? "Thinking")
                        .font(ClaudeTheme.sans(10, weight: .semibold))
                        .foregroundStyle(ClaudeTheme.cream)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let since = model.busySince {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(Elapsed.string(context.date.timeIntervalSince(since)))
                                .font(ClaudeTheme.sans(9.5))
                                .monospacedDigit()
                                .foregroundStyle(ClaudeTheme.secondary)
                        }
                    }
                }
            }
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
