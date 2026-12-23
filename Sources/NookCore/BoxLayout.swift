import Foundation

public extension BoxWidget {
    /// Calendar and System are too tall to share a column.
    var needsWholeColumn: Bool { self == .calendar || self == .system }
}

/// One place in the Box. `index` is one past the last widget for the free place at the end of a column.
public struct BoxSlot: Hashable, Sendable {
    public var column: Int
    public var index: Int

    public init(column: Int, index: Int) {
        self.column = column
        self.index = index
    }
}

/// What the Box shows and where: three columns, each with one tall widget or up to three stacked ones.
/// Every widget is shown at most once, and at least one is always left. Columns may be empty.
public struct BoxLayout: Equatable, Sendable {
    public static let columnCount = 3
    public static let stackLimit = 3

    /// Always `columnCount` columns.
    public private(set) var columns: [[BoxWidget]]

    private static let standardColumns: [[BoxWidget]] = [[.calendar], [.system], [.airdrop, .focus, .clipboard]]
    public static let standard = BoxLayout(columns: standardColumns)

    /// Drops whatever doesn't fit; the standard layout if nothing is left.
    public init(columns: [[BoxWidget]]) {
        var seen = Set<BoxWidget>()
        var result: [[BoxWidget]] = []
        for column in columns.prefix(Self.columnCount) {
            var kept: [BoxWidget] = []
            for widget in column where Self.hasRoom(kept) && !(widget.needsWholeColumn && !kept.isEmpty) {
                if seen.insert(widget).inserted { kept.append(widget) }
            }
            result.append(kept)
        }
        while result.count < Self.columnCount { result.append([]) }
        if seen.isEmpty { result = Self.standardColumns }
        self.columns = result
    }

    // MARK: Reading

    /// All shown widgets, column by column.
    public var widgets: [BoxWidget] { columns.flatMap { $0 } }

    /// Empty columns take no space.
    public var shownColumns: [Int] { columns.indices.filter { !columns[$0].isEmpty } }

    /// The last widget stays.
    public var canRemove: Bool { widgets.count > 1 }

    public func contains(_ widget: BoxWidget) -> Bool { widgets.contains(widget) }

    public func widget(at slot: BoxSlot) -> BoxWidget? {
        guard columns.indices.contains(slot.column), columns[slot.column].indices.contains(slot.index) else { return nil }
        return columns[slot.column][slot.index]
    }

    public func slot(of widget: BoxWidget) -> BoxSlot? {
        for (column, widgets) in columns.enumerated() {
            if let index = widgets.firstIndex(of: widget) { return BoxSlot(column: column, index: index) }
        }
        return nil
    }

    /// The column's widgets, plus the free place at its end if one more fits.
    public func slots(in column: Int) -> [BoxSlot] {
        guard columns.indices.contains(column) else { return [] }
        let count = columns[column].count + (Self.hasRoom(columns[column]) ? 1 : 0)
        return (0..<count).map { BoxSlot(column: column, index: $0) }
    }

    /// Calendar and System keep their own width next to other columns. Without any others, the first
    /// of the two fills the rest.
    public func isFlexible(_ column: Int) -> Bool {
        guard columns.indices.contains(column), let first = columns[column].first else { return false }
        if !first.needsWholeColumn { return true }
        let others = shownColumns.contains { columns[$0].first?.needsWholeColumn == false }
        return !others && (first == .calendar || !contains(.calendar))
    }

    private static func hasRoom(_ column: [BoxWidget]) -> Bool {
        column.count < stackLimit && column.first?.needsWholeColumn != true
    }

    // MARK: Changing

    /// Shows `widget` in this slot: adds it to a free slot, or replaces what is there.
    /// If it was already shown somewhere else it moves, and the replaced widget takes its old place if it fits.
    /// A widget that needs a whole column takes over the column, or changes places with it.
    public mutating func place(_ widget: BoxWidget, at slot: BoxSlot) {
        guard columns.indices.contains(slot.column), slot.index >= 0, self.widget(at: slot) != widget else { return }
        let source = self.slot(of: widget)

        if widget.needsWholeColumn {
            if let source {
                columns.swapAt(source.column, slot.column)
            } else {
                columns[slot.column] = [widget]
            }
            return
        }

        guard let current = self.widget(at: slot) else {
            guard Self.hasRoom(columns[slot.column]) else { return }
            if let source { columns[source.column].remove(at: source.index) }
            columns[slot.column].append(widget)
            return
        }

        if let source {
            if current.needsWholeColumn && columns[source.column].count > 1 {
                columns[source.column].remove(at: source.index)
            } else {
                columns[source.column][source.index] = current
            }
        }
        columns[slot.column][slot.index] = widget
    }

    /// Does nothing for a free slot and for the last widget.
    public mutating func remove(at slot: BoxSlot) {
        guard canRemove, widget(at: slot) != nil else { return }
        columns[slot.column].remove(at: slot.index)
    }

    public mutating func reset() {
        self = .standard
    }
}

// MARK: - Saving

/// Reads whatever it can: another version may have saved widgets this one doesn't know.
extension BoxLayout: Codable {
    private enum CodingKeys: String, CodingKey { case columns }

    private struct SavedWidget: Decodable {
        let widget: BoxWidget?

        init(from decoder: Decoder) throws {
            let name = try? decoder.singleValueContainer().decode(String.self)
            widget = name.flatMap { BoxWidget(rawValue: $0) }
        }
    }

    private struct SavedColumn: Decodable {
        let widgets: [BoxWidget]

        init(from decoder: Decoder) throws {
            let saved = try? decoder.singleValueContainer().decode([SavedWidget].self)
            widgets = (saved ?? []).compactMap { $0.widget }
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        let saved = try? container?.decode([SavedColumn].self, forKey: .columns)
        self.init(columns: (saved ?? []).map { $0.widgets })
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(columns, forKey: .columns)
    }

    /// The layout in a saved JSON text; the standard one if there is none or it can't be read.
    public init(json: String?) {
        let decoded = json.flatMap { try? JSONDecoder().decode(BoxLayout.self, from: Data($0.utf8)) }
        self = decoded ?? .standard
    }

    public var json: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
