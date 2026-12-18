import AppKit
import SwiftUI
import NookCore

struct ChatView: View {
    @ObservedObject var chat: ChatModel
    @ObservedObject var state: NotchViewState
    @ObservedObject private var model = AppModel.shared
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            header
            switch model.chatKind {
            case .web:
                WebChatView(web: .shared) { focused in
                    if state.inputFocused != focused { state.inputFocused = focused }
                }
            case .code:
                codeChat
            }
        }
        .onChange(of: inputFocused) { _, focused in
            if model.chatKind == .code { state.inputFocused = focused }
        }
        .onChange(of: state.focusRequest) { _, _ in
            if model.chatKind == .web {
                WebChatController.shared.focus()
            } else {
                inputFocused = true
            }
        }
        .onChange(of: model.chatKind) { _, _ in
            // The other chat had the keyboard; don't keep the notch pinned for it.
            inputFocused = false
            state.inputFocused = false
        }
        .onChange(of: chat.input) { old, new in
            // Keystrokes, not sending (clears the field) or pasting a whole block.
            if abs(new.count - old.count) <= 3 { model.noteTyping() }
        }
    }

    /// "Chat | Code" on the left; the model menu (Code) or page buttons (Chat) on the right.
    private var header: some View {
        HStack(spacing: 6) {
            ChatKindToggle(kind: $model.chatKind)
            Spacer(minLength: 0)
            switch model.chatKind {
            case .code:
                ModelPicker(selection: $chat.modelId)
            case .web:
                WebChatButtons(web: .shared)
            }
        }
        .frame(height: 22)
    }

    @ViewBuilder private var codeChat: some View {
        VStack(spacing: 8) {
            if chat.messages.isEmpty {
                EmptyChat(model: chat.model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(chat.messages) { message in
                                MessageRow(message: message, phase: chat.phase)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .padding(.vertical, 4)
                    }
                    .onChange(of: chat.scrollToken) { _, _ in
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                    .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            inputBar
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask Claude…", text: $chat.input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(ClaudeTheme.sans(13))
                .foregroundStyle(ClaudeTheme.cream)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit { chat.send() }
                .padding(.vertical, 4)
            Button {
                chat.isStreaming ? chat.stop() : chat.send()
            } label: {
                Image(systemName: chat.isStreaming ? "stop.fill" : "arrow.up")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ClaudeTheme.ink)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(canSend || chat.isStreaming ? ClaudeTheme.orange : ClaudeTheme.cardHigh))
            }
            .buttonStyle(.plain)
            .disabled(!canSend && !chat.isStreaming)
            .help(chat.isStreaming ? "Stop" : "Send (Return)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ClaudeTheme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(inputFocused ? ClaudeTheme.orange.opacity(0.5) : ClaudeTheme.stroke))
        .contentShape(Rectangle())
        .onTapGesture { inputFocused = true }
    }

    private var canSend: Bool {
        !chat.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// "Chat | Code": claude.ai with your account (memories, projects) or the Claude Code CLI.
private struct ChatKindToggle: View {
    @Binding var kind: ChatKind
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            segment(.web, title: "Chat", systemImage: "bubble.left.fill",
                    help: "claude.ai: your account, memories and projects")
            segment(.code, title: "Code", systemImage: "chevron.left.forwardslash.chevron.right",
                    help: "Claude Code on this Mac")
        }
        .padding(2)
        .background(Capsule().fill(ClaudeTheme.card))
        .overlay(Capsule().stroke(ClaudeTheme.stroke))
        .fixedSize()
    }

    private func segment(_ value: ChatKind, title: String, systemImage: String, help: String) -> some View {
        let selected = kind == value
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { kind = value }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage).font(.system(size: 8, weight: .semibold))
                Text(title).font(ClaudeTheme.sans(10.5, weight: .semibold))
            }
            .foregroundStyle(selected ? ClaudeTheme.ink : ClaudeTheme.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                if selected {
                    Capsule().fill(ClaudeTheme.orange).matchedGeometryEffect(id: "chatKind", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Reload / open in browser, for the claude.ai page.
private struct WebChatButtons: View {
    @ObservedObject var web: WebChatController

    var body: some View {
        HStack(spacing: 2) {
            if web.isLoading {
                ProgressView().controlSize(.mini).frame(width: 22, height: 20)
            } else {
                HeaderIconButton(systemImage: "arrow.clockwise", help: "Reload") { web.reload() }
            }
            HeaderIconButton(systemImage: "safari", help: "Open in browser") { web.openInBrowser() }
        }
    }
}

private struct HeaderIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovering ? ClaudeTheme.cream : ClaudeTheme.secondary)
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? ClaudeTheme.cardHigh : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct EmptyChat: View {
    let model: ClaudeModel

    var body: some View {
        VStack(spacing: 10) {
            SparkShape().fill(ClaudeTheme.orange).frame(width: 26, height: 26)
            Text("How can I help?")
                .font(ClaudeTheme.serif(19))
                .foregroundStyle(ClaudeTheme.cream)
            Text("Chatting with \(model.name) through Claude Code")
                .font(ClaudeTheme.sans(11))
                .foregroundStyle(ClaudeTheme.tertiary)
        }
    }
}

struct ModelPicker: View {
    @Binding var selection: String

    var body: some View {
        Menu {
            ForEach(ClaudeModel.all) { model in
                Button {
                    selection = model.id
                } label: {
                    if model.id == selection {
                        Label("\(model.name) · \(model.blurb)", systemImage: "checkmark")
                    } else {
                        Text("\(model.name) · \(model.blurb)")
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(ClaudeModel.named(selection).short)
                    .font(ClaudeTheme.sans(11, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(ClaudeTheme.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(ClaudeTheme.cardHigh))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose a model")
    }
}

private struct MessageRow: View {
    let message: ChatModel.Message
    let phase: String?
    @State private var hovering = false

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(ClaudeTheme.sans(12.5))
                    .foregroundStyle(ClaudeTheme.cream)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(ClaudeTheme.cardHigh))
            }
        case .assistant:
            HStack(alignment: .top, spacing: 8) {
                SparkShape()
                    .fill(ClaudeTheme.orange)
                    .frame(width: 13, height: 13)
                    .rotationEffect(.degrees(message.streaming ? 360 : 0))
                    .animation(message.streaming ? .linear(duration: 2.4).repeatForever(autoreverses: false) : .default,
                               value: message.streaming)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 6) {
                    if message.text.isEmpty && message.streaming {
                        HStack(spacing: 6) {
                            MiniClaude(pose: .type, pixel: 1.3)
                            Text(phase ?? "Thinking…")
                                .font(ClaudeTheme.sans(11.5))
                                .foregroundStyle(ClaudeTheme.secondary)
                        }
                    } else {
                        FormattedText(text: message.text)
                        if message.streaming, let phase {
                            Text(phase).font(ClaudeTheme.sans(10.5)).foregroundStyle(ClaudeTheme.tertiary)
                        }
                    }
                }
                Spacer(minLength: 0)
                if hovering && !message.streaming && !message.text.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 10))
                            .foregroundStyle(ClaudeTheme.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Copy")
                }
            }
            .onHover { hovering = $0 }
            .contextMenu {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                }
            }
        case .error:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(ClaudeTheme.orangeSoft)
                    .padding(.top, 2)
                Text(message.text)
                    .font(ClaudeTheme.sans(11.5))
                    .foregroundStyle(ClaudeTheme.orangeSoft)
                    .textSelection(.enabled)
            }
        }
    }
}

/// Claude's reply: serif prose with inline markdown, plus monospaced code blocks.
struct FormattedText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(MessageFormatter.segments(text).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .text(let prose):
                    Text(Self.attributed(prose))
                        .font(ClaudeTheme.serif(13.5))
                        .foregroundStyle(ClaudeTheme.cream)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(_, let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(ClaudeTheme.mono(11))
                            .foregroundStyle(ClaudeTheme.cream.opacity(0.92))
                            .textSelection(.enabled)
                            .padding(8)
                    }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
                }
            }
        }
    }

    static func attributed(_ prose: String) -> AttributedString {
        // Light touch for block syntax the inline parser ignores.
        let lines = prose.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                return title.isEmpty ? "" : "**\(title)**"
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let indent = String(line.prefix(while: { $0 == " " }))
                return indent + "• " + trimmed.dropFirst(2)
            }
            return line
        }
        let joined = lines.joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: joined, options: options)) ?? AttributedString(joined)
    }
}
