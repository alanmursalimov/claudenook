import XCTest
@testable import NookCore

final class BoxLayoutTests: XCTestCase {
    private func slot(_ column: Int, _ index: Int) -> BoxSlot { BoxSlot(column: column, index: index) }

    func testStandardIsTheOldBox() {
        XCTAssertEqual(BoxLayout.standard.columns, [[.calendar], [.system], [.airdrop, .focus, .clipboard]])
        XCTAssertEqual(BoxLayout.standard.shownColumns, [0, 1, 2])
        XCTAssertEqual((0..<3).map { BoxLayout.standard.isFlexible($0) }, [false, false, true])
    }

    func testInitKeepsTheRules() {
        // Duplicates, a fourth stacked widget, whole-column widgets in a stack and extra columns go.
        let layout = BoxLayout(columns: [[.music, .calendar, .music, .notes, .apps, .focus], [.system, .airdrop], [], [.weather]])
        XCTAssertEqual(layout.columns, [[.music, .notes, .apps], [.system], []])
        XCTAssertEqual(BoxLayout(columns: [[.notes]]).columns, [[.notes], [], []])
        XCTAssertEqual(BoxLayout(columns: []), .standard)
        XCTAssertEqual(BoxLayout(columns: [[], [], []]), .standard)
    }

    func testReplaceWithANewWidget() {
        var layout = BoxLayout.standard
        layout.place(.music, at: slot(2, 1))
        XCTAssertEqual(layout.columns, [[.calendar], [.system], [.airdrop, .music, .clipboard]])
        layout.place(.weather, at: slot(0, 0))
        XCTAssertEqual(layout.columns, [[.weather], [.system], [.airdrop, .music, .clipboard]])
        // What is already there stays.
        layout.place(.weather, at: slot(0, 0))
        XCTAssertEqual(layout.columns, [[.weather], [.system], [.airdrop, .music, .clipboard]])
    }

    func testPlacingAShownWidgetSwaps() {
        var layout = BoxLayout(columns: [[.music, .notes], [.weather], [.apps]])
        layout.place(.notes, at: slot(0, 0))
        XCTAssertEqual(layout.columns, [[.notes, .music], [.weather], [.apps]])
        layout.place(.weather, at: slot(0, 1))
        XCTAssertEqual(layout.columns, [[.notes, .weather], [.music], [.apps]])
    }

    func testWholeColumnWidgets() {
        // Changes places with the whole column.
        var layout = BoxLayout.standard
        layout.place(.calendar, at: slot(2, 1))
        XCTAssertEqual(layout.columns, [[.airdrop, .focus, .clipboard], [.system], [.calendar]])
        layout.place(.system, at: slot(2, 0))
        XCTAssertEqual(layout.columns, [[.airdrop, .focus, .clipboard], [.calendar], [.system]])
        // Not shown yet: takes over the column.
        layout = BoxLayout(columns: [[.music, .notes], [.weather], []])
        layout.place(.system, at: slot(0, 1))
        XCTAssertEqual(layout.columns, [[.system], [.weather], []])
        layout.place(.calendar, at: slot(2, 0))
        XCTAssertEqual(layout.columns, [[.system], [.weather], [.calendar]])
        // Swaps with a single widget, but can't go into a stack.
        layout.place(.weather, at: slot(0, 0))
        XCTAssertEqual(layout.columns, [[.weather], [.system], [.calendar]])
        layout = .standard
        layout.place(.focus, at: slot(0, 0))
        XCTAssertEqual(layout.columns, [[.focus], [.system], [.airdrop, .clipboard]])
    }

    func testAddAndMove() {
        var layout = BoxLayout(columns: [[.music], [.calendar], []])
        layout.place(.notes, at: slot(0, 1))
        layout.place(.apps, at: slot(0, 2))
        XCTAssertEqual(layout.columns, [[.music, .notes, .apps], [.calendar], []])
        // Full stacks and whole-column widgets take nothing more.
        layout.place(.weather, at: slot(0, 3))
        layout.place(.weather, at: slot(1, 1))
        XCTAssertFalse(layout.contains(.weather))
        // Moving to a free slot leaves the old place.
        layout.place(.music, at: slot(2, 0))
        XCTAssertEqual(layout.columns, [[.notes, .apps], [.calendar], [.music]])
        layout.place(.notes, at: slot(0, 2))
        XCTAssertEqual(layout.columns, [[.apps, .notes], [.calendar], [.music]])
        // Slots that don't exist change nothing.
        let before = layout
        layout.place(.weather, at: slot(3, 0))
        layout.place(.weather, at: slot(0, -1))
        XCTAssertEqual(layout, before)
    }

    func testRemoveAndReset() {
        var layout = BoxLayout(columns: [[.calendar], [.music, .notes], []])
        layout.remove(at: slot(1, 0))
        XCTAssertEqual(layout.columns, [[.calendar], [.notes], []])
        layout.remove(at: slot(1, 1))
        layout.remove(at: slot(2, 0))
        layout.remove(at: slot(9, 0))
        XCTAssertEqual(layout.widgets, [.calendar, .notes])
        layout.remove(at: slot(0, 0))
        XCTAssertEqual(layout.shownColumns, [1])
        // The last one stays.
        XCTAssertFalse(layout.canRemove)
        layout.remove(at: slot(1, 0))
        XCTAssertEqual(layout.columns, [[], [.notes], []])
        layout.reset()
        XCTAssertEqual(layout, .standard)
    }

    func testSlots() {
        let layout = BoxLayout(columns: [[.calendar], [.music], []])
        XCTAssertEqual(layout.slots(in: 0), [slot(0, 0)])
        XCTAssertEqual(layout.slots(in: 1), [slot(1, 0), slot(1, 1)])
        XCTAssertEqual(layout.slots(in: 2), [slot(2, 0)])
        XCTAssertEqual(layout.slots(in: 3), [])
        XCTAssertEqual(BoxLayout.standard.slots(in: 2).count, 3)
        XCTAssertEqual(layout.slot(of: .music), slot(1, 0))
        XCTAssertNil(layout.slot(of: .notes))
    }

    func testSomeColumnAlwaysFillsTheBox() {
        XCTAssertTrue(BoxLayout(columns: [[.calendar]]).isFlexible(0))
        XCTAssertTrue(BoxLayout(columns: [[], [.system]]).isFlexible(1))
        let both = BoxLayout(columns: [[.system], [.calendar]])
        XCTAssertEqual((0..<3).map { both.isFlexible($0) }, [false, true, false])
        let mixed = BoxLayout(columns: [[.music], [.calendar], [.notes, .apps]])
        XCTAssertEqual((0..<3).map { mixed.isFlexible($0) }, [true, false, true])
    }

    func testRandomChangesKeepTheRules() {
        var generator = SystemRandomNumberGenerator()
        var layout = BoxLayout.standard
        for _ in 0..<2000 {
            let slot = BoxSlot(column: Int.random(in: 0..<3, using: &generator), index: Int.random(in: 0..<4, using: &generator))
            if Bool.random(using: &generator) {
                layout.remove(at: slot)
            } else if let widget = BoxWidget.allCases.randomElement(using: &generator) {
                layout.place(widget, at: slot)
            }
            // The initializer enforces every rule, so a valid layout comes out unchanged.
            XCTAssertEqual(BoxLayout(columns: layout.columns), layout)
            XCTAssertFalse(layout.widgets.isEmpty)
        }
    }

    // MARK: Saving

    func testRoundTrip() {
        let layout = BoxLayout(columns: [[.clipboardHistory], [], [.worldClock, .weather]])
        XCTAssertEqual(BoxLayout(json: layout.json), layout)
        XCTAssertEqual(layout.json, #"{"columns":[["clipboardHistory"],[],["worldClock","weather"]]}"#)
    }

    func testReadsUnknownWidgetsAndGarbage() {
        XCTAssertEqual(BoxLayout(json: #"{"columns":[["stocks","music"],[42,"notes",{"a":1}],"system"],"theme":"x"}"#).columns,
                       [[.music], [.notes], []])
        for garbage in ["", "hello", "[]", "42", "{}", #"{"columns":7}"#, #"{"columns":[["stocks"]]}"#, #"{"columns":[]}"#] {
            XCTAssertEqual(BoxLayout(json: garbage), .standard, garbage)
        }
        XCTAssertEqual(BoxLayout(json: nil), .standard)
    }
}
