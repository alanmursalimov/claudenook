import SwiftUI
import NookCore

/// The small "Customize" handle under the cards.
struct CustomizeButton: View {
    /// The free strip below the Box content.
    static let height: CGFloat = 12

    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 7.5, weight: .semibold))
                Text("Customize").font(ClaudeTheme.sans(8.5, weight: .medium))
            }
            .foregroundStyle(hovering ? ClaudeTheme.cream : ClaudeTheme.tertiary)
            .frame(width: 90, height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Choose what the Box shows")
    }
}

/// Edit mode of the Box: every slot as a tile you can change or remove, plus the free slots.
/// Everything, the widget picker too, is drawn inside the panel: a menu hanging out of it would let the
/// panel close as soon as the mouse follows it. Changes are saved right away.
struct BoxEditView: View {
    let done: () -> Void
    @ObservedObject private var store = BoxLayoutStore.shared
    /// The slot whose widget is being chosen.
    @State private var picking: BoxSlot?

    init(done: @escaping () -> Void) {
        self.done = done
    }

    var body: some View {
        VStack(spacing: 8) {
            header.frame(height: 22)
            // Stacked, so the two don't share the height while one fades into the other.
            ZStack {
                if let slot = picking {
                    BoxWidgetGrid(layout: store.layout, slot: slot) { widget in
                        store.update { $0.place(widget, at: slot) }
                        setPicking(nil)
                    }
                    .transition(.opacity)
                } else {
                    columns.transition(.opacity)
                }
            }
        }
    }

    private func setPicking(_ slot: BoxSlot?) {
        withAnimation(.easeOut(duration: 0.15)) { picking = slot }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Text(picking == nil ? "Customize the Box" : "Choose a widget")
                .font(ClaudeTheme.serif(14, weight: .medium))
                .foregroundStyle(ClaudeTheme.cream)
            Text(picking == nil ? "Click a card to change it" : "One that's already shown changes places")
                .font(ClaudeTheme.sans(10))
                .foregroundStyle(ClaudeTheme.tertiary)
            Spacer(minLength: 4)
            if picking == nil {
                Button("Reset") {
                    withAnimation(.easeOut(duration: 0.15)) { store.reset() }
                }
                .buttonStyle(QuietPillButtonStyle())
                .disabled(store.layout == .standard)
                .opacity(store.layout == .standard ? 0.4 : 1)
                .help("Back to the original cards")
                Button("Done", action: done)
                    .buttonStyle(PillButtonStyle())
            } else {
                Button("Cancel") { setPicking(nil) }
                    .buttonStyle(QuietPillButtonStyle())
            }
        }
        .lineLimit(1)
    }

    // MARK: Slots

    private var columns: some View {
        HStack(spacing: 8) {
            ForEach(0..<BoxLayout.columnCount, id: \.self) { column in
                VStack(spacing: 6) {
                    ForEach(store.layout.slots(in: column), id: \.self) { slot in
                        tile(slot)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func tile(_ slot: BoxSlot) -> some View {
        if let widget = store.layout.widget(at: slot) {
            BoxSlotTile(widget: widget, pick: { setPicking(slot) }, remove: remover(slot))
        } else {
            // A free column is one big "+"; under other cards it stays small.
            BoxAddTile(caption: slot.index == 0 ? "Empty column" : "Add") { setPicking(slot) }
                .frame(maxHeight: slot.index == 0 ? .infinity : 30)
        }
    }

    /// nil for the last widget: the Box never gets empty.
    private func remover(_ slot: BoxSlot) -> (() -> Void)? {
        guard store.layout.canRemove else { return nil }
        return {
            withAnimation(.easeOut(duration: 0.15)) { store.update { $0.remove(at: slot) } }
        }
    }
}

private struct BoxSlotTile: View {
    let widget: BoxWidget
    let pick: () -> Void
    let remove: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 7) {
                Image(systemName: widget.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ClaudeTheme.orange)
                    .frame(width: 18)
                Text(widget.title)
                    .font(ClaudeTheme.sans(11, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.cream)
                    .lineLimit(2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(ClaudeTheme.tertiary)
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(hovering ? ClaudeTheme.cardHigh : ClaudeTheme.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Change this card")
        .overlay(alignment: .trailing) {
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(ClaudeTheme.secondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove \(widget.title)")
            }
        }
    }
}

private struct BoxAddTile: View {
    let caption: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                Text(caption).font(ClaudeTheme.sans(10.5, weight: .medium))
            }
            .foregroundStyle(hovering ? ClaudeTheme.cream : ClaudeTheme.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ClaudeTheme.orange.opacity(hovering ? 0.7 : 0.35),
                              style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Add a widget here")
    }
}

/// All widgets, four in a row, filling the space of the cards.
private struct BoxWidgetGrid: View {
    let layout: BoxLayout
    let slot: BoxSlot
    let pick: (BoxWidget) -> Void

    private static let perRow = 4
    private static let rows: [[BoxWidget]] = {
        let all = BoxWidget.allCases
        let count = BoxWidgetGrid.perRow
        return stride(from: 0, to: all.count, by: count).map { Array(all[$0..<min($0 + count, all.count)]) }
    }()

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row) { widget in
                        BoxWidgetCell(widget: widget, caption: caption(widget),
                                      selected: layout.widget(at: slot) == widget) { pick(widget) }
                    }
                    // Keeps the last row's cells as wide as the others.
                    ForEach(row.count..<Self.perRow, id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private func caption(_ widget: BoxWidget) -> String? {
        if layout.widget(at: slot) == widget { return "Here now" }
        if layout.contains(widget) { return "Shown" }
        return widget.needsWholeColumn ? "Whole column" : nil
    }
}

private struct BoxWidgetCell: View {
    let widget: BoxWidget
    let caption: String?
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: widget.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? ClaudeTheme.ink : ClaudeTheme.orange)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(widget.title)
                        .font(ClaudeTheme.sans(10.5, weight: .semibold))
                        .foregroundStyle(selected ? ClaudeTheme.ink : ClaudeTheme.cream)
                        .lineLimit(2)
                    if let caption {
                        Text(caption)
                            .font(ClaudeTheme.sans(9))
                            .foregroundStyle(selected ? ClaudeTheme.ink.opacity(0.7) : ClaudeTheme.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(background))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ClaudeTheme.stroke))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var background: Color {
        if selected { return ClaudeTheme.orange }
        return hovering ? ClaudeTheme.cardHigh : ClaudeTheme.card
    }
}

// MARK: - Settings

/// The same choices in Settings: one picker per slot, plus the widgets' own settings.
struct BoxSettingsSection: View {
    @ObservedObject private var store = BoxLayoutStore.shared

    var body: some View {
        Section {
            ForEach(0..<BoxLayout.columnCount, id: \.self) { column in
                ForEach(store.layout.slots(in: column), id: \.self) { slot in
                    slotPicker(slot)
                }
            }
            HStack {
                Spacer()
                Button("Reset to original") { store.reset() }
                    .disabled(store.layout == .standard)
            }
            BoxWidgetSettings()
        } header: {
            Text("Box")
        } footer: {
            Text("Each column holds up to three widgets; Calendar and System need one to themselves. Picking a widget that's already shown moves it. You can also do this in the Box itself, with Customize under the cards.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func slotPicker(_ slot: BoxSlot) -> some View {
        let isFree = store.layout.widget(at: slot) == nil
        return Picker(label(slot), selection: selection(slot)) {
            // The last widget can't be removed.
            if isFree || store.layout.canRemove {
                Text("Nothing").tag(BoxWidget?.none)
            }
            ForEach(BoxWidget.allCases) { widget in
                Label(widget.title, systemImage: widget.symbol).tag(BoxWidget?.some(widget))
            }
        }
    }

    private func label(_ slot: BoxSlot) -> String {
        let names = ["Left column", "Middle column", "Right column"]
        let name = names.indices.contains(slot.column) ? names[slot.column] : "Column \(slot.column + 1)"
        return slot.index == 0 ? name : "\(name), \(slot.index + 1)"
    }

    private func selection(_ slot: BoxSlot) -> Binding<BoxWidget?> {
        Binding(
            get: { store.layout.widget(at: slot) },
            set: { widget in
                store.update { layout in
                    if let widget {
                        layout.place(widget, at: slot)
                    } else {
                        layout.remove(at: slot)
                    }
                }
            }
        )
    }
}
