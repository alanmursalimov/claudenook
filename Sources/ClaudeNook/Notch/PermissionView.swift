import SwiftUI
import NookCore

/// Claude Code asks for permission: the desktop app's approve / deny card, shrunk into the notch.
/// No keyboard shortcuts on purpose, so nothing gets approved by a stray key press.
struct PermissionView: View {
    @ObservedObject var model: AppModel
    let notchSize: CGSize

    var body: some View {
        if let pending = model.permissions.first {
            VStack(alignment: .leading, spacing: 0) {
                header(pending)
                Group {
                    if pending.info.questions.isEmpty {
                        content(pending)
                    } else {
                        QuestionCard(questions: pending.info.questions) { answer(pending, $0) }
                    }
                }
                    .id(pending.id)
                    .transition(.opacity)
            }
            .animation(.easeOut(duration: 0.15), value: pending.id)
        }
    }

    /// Spark and "Claude Code" left of the camera, project and queue right of it.
    private func header(_ pending: PendingPermission) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                SparkShape().fill(ClaudeTheme.orange).frame(width: 11, height: 11)
                Text(pending.fromDesktopApp ? "Claude" : "Claude Code")
                    .font(ClaudeTheme.sans(10.5, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.cream)
            }
            .padding(.leading, 12)
            .fixedSize()
            Spacer(minLength: notchSize.width + 12)
            HStack(spacing: 6) {
                Text(pending.fromNotchChat ? "Notch chat" : pending.fromDesktopApp ? "Claude app" : pending.info.projectName)
                    .font(ClaudeTheme.sans(10.5, weight: .medium))
                    .foregroundStyle(ClaudeTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if model.permissions.count > 1 {
                    Text("1 of \(model.permissions.count)")
                        .font(ClaudeTheme.sans(9.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(ClaudeTheme.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(ClaudeTheme.orangeSoft))
                        .fixedSize()
                }
            }
            .padding(.trailing, 12)
        }
        .frame(height: max(notchSize.height, 30))
    }

    private func content(_ pending: PendingPermission) -> some View {
        let info = pending.info
        return VStack(alignment: .leading, spacing: 6) {
            Text("Allow \(info.title)?")
                .font(ClaudeTheme.serif(15, weight: .medium))
                .foregroundStyle(ClaudeTheme.cream)
                .lineLimit(1)
                .truncationMode(.middle)

            if !info.detail.isEmpty {
                ScrollView(.vertical) {
                    Text(info.detail)
                        .font(ClaudeTheme.mono(11))
                        .foregroundStyle(ClaudeTheme.cream.opacity(0.92))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                }
                .frame(height: Self.detailHeight(info.detail))
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ClaudeTheme.card))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(ClaudeTheme.stroke))
            }

            if let description = info.description {
                Text(description)
                    .font(ClaudeTheme.sans(10.5))
                    .foregroundStyle(ClaudeTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(description)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if pending.fromDesktopApp {
                    Button("Answer in app") { answer(pending, .passToTerminal) }
                        .buttonStyle(TextLinkStyle())
                        .help("Close this card and answer in the Claude app")
                } else if !pending.fromNotchChat {
                    Button("Answer in Claude Code") { answer(pending, .passToTerminal) }
                        .buttonStyle(TextLinkStyle())
                        .help("Let Claude Code ask in its own window instead")
                }
                Spacer(minLength: 8)
                Button("Deny") { answer(pending, .deny) }
                    .buttonStyle(DecisionButtonStyle(primary: false))
                if pending.showsAlways {
                    Button("Always allow") { answer(pending, .allowAlways) }
                        .buttonStyle(DecisionButtonStyle(primary: !pending.showsAllow))
                        .help(pending.appAlwaysLabel.map { "Presses \"\($0)\" in the Claude app" }
                            ?? "Allow, and add the rule Claude Code suggested so it doesn't ask again")
                }
                if pending.showsAllow {
                    Button("Allow") { answer(pending, .allow) }
                        .buttonStyle(DecisionButtonStyle(primary: true))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func answer(_ pending: PendingPermission, _ decision: PermissionDecision) {
        model.answerPermission(pending.id, decision)
    }

    /// Up to four lines of monospaced text; longer details scroll.
    static func detailHeight(_ text: String) -> CGFloat {
        // About 58 characters of 11 pt monospaced text fit in one line of the box.
        let perLine = 58.0
        var lines = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lines += max(1, Int((Double(line.count) / perLine).rounded(.up)))
            if lines >= 4 { break }
        }
        let lineHeight: CGFloat = 13.5
        return CGFloat(min(4, max(1, lines))) * lineHeight + 12
    }
}

/// Claude asks a multiple-choice question: pick, then Send. Several questions come one after another.
private struct QuestionCard: View {
    let questions: [PermissionQuestion]
    let decide: (PermissionDecision) -> Void
    @State private var index = 0
    /// Picked options by question.
    @State private var picked: [Int: Set<Int>] = [:]

    private var current: PermissionQuestion { questions[index] }
    private var isLast: Bool { index == questions.count - 1 }
    private var hasPick: Bool { !(picked[index] ?? []).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            title
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    ForEach(current.options.indices, id: \.self) { option in
                        QuestionOptionRow(option: current.options[option], multiSelect: current.multiSelect,
                                          selected: picked[index]?.contains(option) ?? false) { toggle(option) }
                    }
                }
            }
            .id(index)
            .frame(maxHeight: .infinity)
            buttons
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            if questions.count > 1 || current.multiSelect {
                Text(caption)
                    .font(ClaudeTheme.sans(9.5, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.tertiary)
            }
            Text(current.question)
                .font(ClaudeTheme.serif(14, weight: .medium))
                .foregroundStyle(ClaudeTheme.cream)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(current.question)
        }
    }

    private var caption: String {
        var parts: [String] = []
        if questions.count > 1 { parts.append("Question \(index + 1) of \(questions.count)") }
        if current.multiSelect { parts.append("Pick one or more") }
        return parts.joined(separator: " · ")
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Button("Answer in Claude Code") { decide(.passToTerminal) }
                .buttonStyle(TextLinkStyle())
                .help("Close this card and answer there, e.g. to type your own answer")
            Spacer(minLength: 8)
            if index > 0 {
                Button("Back") { index -= 1 }
                    .buttonStyle(DecisionButtonStyle(primary: false))
            } else {
                Button("Skip") { decide(.deny) }
                    .buttonStyle(DecisionButtonStyle(primary: false))
                    .help("Don't answer; Claude is told that you declined")
            }
            Button(isLast ? "Send" : "Next") { advance() }
                .buttonStyle(DecisionButtonStyle(primary: true))
                .disabled(!hasPick)
                .opacity(hasPick ? 1 : 0.45)
        }
    }

    private func toggle(_ option: Int) {
        var set = picked[index] ?? []
        if !current.multiSelect {
            set = [option]
        } else if set.contains(option) {
            set.remove(option)
        } else {
            set.insert(option)
        }
        picked[index] = set
    }

    private func advance() {
        guard hasPick else { return }
        guard isLast else {
            index += 1
            return
        }
        var answers: [String: String] = [:]
        for (number, question) in questions.enumerated() {
            answers[question.question] = question.answer(picked: picked[number] ?? [])
        }
        decide(.answer(answers))
    }
}

private struct QuestionOptionRow: View {
    let option: PermissionQuestion.Option
    let multiSelect: Bool
    let selected: Bool
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? ClaudeTheme.orange : ClaudeTheme.tertiary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                        .font(ClaudeTheme.sans(11.5, weight: .semibold))
                        .foregroundStyle(ClaudeTheme.cream)
                    if let description = option.description {
                        Text(description)
                            .font(ClaudeTheme.sans(10))
                            .foregroundStyle(ClaudeTheme.secondary)
                            .lineLimit(2)
                            .help(description)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering || selected ? ClaudeTheme.cardHigh : ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(selected ? ClaudeTheme.orange.opacity(0.7) : ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var symbol: String {
        if multiSelect { return selected ? "checkmark.square.fill" : "square" }
        return selected ? "largecircle.fill.circle" : "circle"
    }
}

/// "Deny" / "Always allow" (dark) and "Allow" (orange) pills.
private struct DecisionButtonStyle: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        PillLabel(label: configuration.label, pressed: configuration.isPressed, primary: primary)
    }
}

private struct PillLabel<Content: View>: View {
    let label: Content
    let pressed: Bool
    let primary: Bool
    @State private var hovering = false

    var body: some View {
        label
            .font(ClaudeTheme.sans(11, weight: .semibold))
            .foregroundStyle(primary ? ClaudeTheme.ink : ClaudeTheme.cream)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(Capsule().fill(fillColor))
            .overlay(Capsule().stroke(primary ? Color.clear : ClaudeTheme.stroke))
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .fixedSize()
    }

    private var fillColor: Color {
        if primary { return pressed ? ClaudeTheme.orangeDeep : (hovering ? ClaudeTheme.orangeSoft : ClaudeTheme.orange) }
        return pressed ? ClaudeTheme.card : (hovering ? ClaudeTheme.cardHigh : ClaudeTheme.cardHigh.opacity(0.75))
    }
}

/// A small text-only button.
private struct TextLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TextLinkLabel(label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct TextLinkLabel<Content: View>: View {
    let label: Content
    let pressed: Bool
    @State private var hovering = false

    var body: some View {
        label
            .font(ClaudeTheme.sans(10.5, weight: .medium))
            .foregroundStyle(hovering ? ClaudeTheme.secondary : ClaudeTheme.tertiary)
            .opacity(pressed ? 0.6 : 1)
            .lineLimit(1)
            .fixedSize()
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
