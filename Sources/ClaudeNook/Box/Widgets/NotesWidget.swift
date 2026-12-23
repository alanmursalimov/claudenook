import AppKit
import SwiftUI

/// One small note, saved as you type.
final class NotesModel: ObservableObject {
    static let shared = NotesModel()

    private static let key = "boxNote"

    @Published var text: String {
        didSet { if text != oldValue { scheduleSave() } }
    }

    private var saved: String
    private var saveWork: DispatchWorkItem?
    private var quitObserver: NSObjectProtocol?

    private init() {
        let stored = UserDefaults.standard.string(forKey: Self.key) ?? ""
        text = stored
        saved = stored
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in self?.save() }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    func save() {
        saveWork?.cancel()
        saveWork = nil
        guard text != saved else { return }
        saved = text
        UserDefaults.standard.set(text, forKey: Self.key)
    }
}

struct NotesWidget: View {
    let size: BoxCardSize
    @ObservedObject private var notes = NotesModel.shared
    @FocusState private var focused: Bool

    var body: some View {
        WidgetCard(size: size) { _ in
            switch size {
            case .compact:
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "note.text")
                        .font(.system(size: 11))
                        .foregroundStyle(ClaudeTheme.orange)
                        .padding(.top, 1)
                    editor(fontSize: 11)
                }
            case .tall:
                VStack(alignment: .leading, spacing: 6) {
                    CardTitle(text: "Quick note", systemImage: "note.text")
                    editor(fontSize: 12)
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: size == .tall ? 14 : 12, style: .continuous)
            .stroke(focused ? ClaudeTheme.orange.opacity(0.5) : .clear)
            .allowsHitTesting(false))
        .onChange(of: focused) { _, isFocused in
            // Keeps the notch open while you type, like the chat field.
            AppModel.shared.notch?.state.inputFocused = isFocused
            if !isFocused { notes.save() }
        }
        .onDisappear {
            notes.save()
            if focused { AppModel.shared.notch?.state.inputFocused = false }
        }
    }

    private func editor(fontSize: CGFloat) -> some View {
        TextEditor(text: $notes.text)
            .font(ClaudeTheme.sans(fontSize))
            .foregroundStyle(ClaudeTheme.cream)
            .tint(ClaudeTheme.orange)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.never)
            .focused($focused)
            .onKeyPress(.escape) {
                focused = false
                return .handled
            }
            // The text view starts 5 pt in; line it up with the title.
            .padding(.leading, -5)
            .overlay(alignment: .topLeading) {
                if notes.text.isEmpty {
                    Text("Write something down…")
                        .font(ClaudeTheme.sans(fontSize))
                        .foregroundStyle(ClaudeTheme.tertiary)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                // The panel isn't the key window until you type in it, and a text view swallows
                // the click that would change that. This takes the first click instead.
                if !focused {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { startTyping() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startTyping() {
        AppModel.shared.notch?.panel.makeKey()
        focused = true
    }
}
