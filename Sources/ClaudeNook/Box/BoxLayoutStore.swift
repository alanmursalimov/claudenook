import Combine
import Foundation
import NookCore

/// The saved Box layout, shared by the Box and Settings.
final class BoxLayoutStore: ObservableObject {
    static let shared = BoxLayoutStore()

    private static let key = "boxLayout"

    @Published private(set) var layout: BoxLayout

    private init() {
        layout = BoxLayout(json: UserDefaults.standard.string(forKey: Self.key))
    }

    /// Saves only real changes: every write to the defaults makes the app re-read its settings.
    func update(_ change: (inout BoxLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        layout = next
        if next == .standard {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else if let json = next.json {
            UserDefaults.standard.set(json, forKey: Self.key)
        }
    }

    func reset() {
        update { $0.reset() }
    }
}
