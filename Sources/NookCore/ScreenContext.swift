import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Where little Claude lives on the current screen.
public enum ScreenContext: String, Equatable, Sendable {
    /// No app windows on this screen: the notch is visible on its own.
    case desktop
    /// A normal app window is up and the menu bar shows.
    case windowed
    /// A fullscreen app: the strip next to the notch is black.
    case fullscreen
}

/// A window as `CGWindowListCopyWindowInfo` reports it (global coordinates, origin top-left).
public struct WindowSnapshot: Equatable, Sendable {
    public var bounds: CGRect
    public var layer: Int
    public var alpha: Double
    public var ownerPID: Int32
    public var ownerName: String?

    public init(bounds: CGRect, layer: Int, alpha: Double = 1, ownerPID: Int32, ownerName: String? = nil) {
        self.bounds = bounds
        self.layer = layer
        self.alpha = alpha
        self.ownerPID = ownerPID
        self.ownerName = ownerName
    }
}

public enum ScreenContextClassifier {
    /// Processes whose layer-0 windows are not "real" app windows.
    public static let ignoredOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "SystemUIServer", "Notification Center",
        "Spotlight", "WindowManager", "Wallpaper", "loginwindow", "TextInputMenuAgent",
    ]

    /// - Parameters:
    ///   - screen: the screen's frame in global CG coordinates (origin top-left).
    ///   - systemFullScreen: the frontmost app reports a fullscreen presentation.
    ///   - menuBarVisible: the menu bar window is on screen.
    public static func classify(screen: CGRect,
                                systemFullScreen: Bool,
                                menuBarVisible: Bool,
                                windows: [WindowSnapshot],
                                ownPID: Int32) -> ScreenContext {
        let relevant = windows.filter { isAppWindow($0, on: screen, ownPID: ownPID) }

        if systemFullScreen && !relevant.isEmpty { return .fullscreen }
        if relevant.isEmpty { return .desktop }

        if !menuBarVisible {
            let covering = relevant.contains { window in
                window.bounds.width >= screen.width - 2
                    && window.bounds.maxY >= screen.maxY - 2
                    && window.bounds.minY <= screen.minY + 60
            }
            if covering { return .fullscreen }
        }
        return .windowed
    }

    /// A normal app window of reasonable size that shows on `screen`.
    static func isAppWindow(_ window: WindowSnapshot, on screen: CGRect, ownPID: Int32) -> Bool {
        guard window.layer == 0, window.alpha > 0.01, window.ownerPID != ownPID else { return false }
        if let owner = window.ownerName, ignoredOwners.contains(owner) { return false }
        guard window.bounds.width >= 120, window.bounds.height >= 80 else { return false }
        let overlap = window.bounds.intersection(screen)
        return !overlap.isNull && overlap.width >= 60 && overlap.height >= 60
    }

    /// Where a window's top edge sits right under the menu bar: little Claude can walk there.
    ///
    /// - Parameters:
    ///   - screen: the screen's frame in global CG coordinates (origin top-left).
    ///   - menuBarHeight: height of the menu bar in points.
    ///   - tolerance: how far below the menu bar a window's top may be and still count.
    /// - Returns: sorted, merged x ranges in points from the screen's left edge.
    public static func topSpans(screen: CGRect,
                                windows: [WindowSnapshot],
                                menuBarHeight: Double,
                                ownPID: Int32,
                                tolerance: Double = 8) -> [ClosedRange<Double>] {
        let underMenuBar = Double(screen.minY) + menuBarHeight
        var spans: [ClosedRange<Double>] = []
        for window in windows where isAppWindow(window, on: screen, ownPID: ownPID) {
            let top = Double(window.bounds.minY)
            // Its top must reach up to the menu bar (or hide behind it), and the window must go on below it.
            guard top <= underMenuBar + tolerance, Double(window.bounds.maxY) > underMenuBar + tolerance else { continue }
            let low = max(0, Double(window.bounds.minX - screen.minX))
            let high = min(Double(screen.width), Double(window.bounds.maxX - screen.minX))
            if low < high { spans.append(low...high) }
        }
        spans.sort { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for span in spans {
            if let last = merged.last, span.lowerBound <= last.upperBound + 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                merged.append(span)
            }
        }
        return merged
    }
}
