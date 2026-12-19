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
    /// - Parameter includeOwn: count this app's own normal windows (like Settings) too.
    static func isAppWindow(_ window: WindowSnapshot, on screen: CGRect, ownPID: Int32, includeOwn: Bool = false) -> Bool {
        guard window.layer == 0, window.alpha > 0.01, includeOwn || window.ownerPID != ownPID else { return false }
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

    /// Owners whose windows never hide a window top (overlays and system furniture).
    static let transparentOwners: Set<String> = ["Window Server", "WindowManager", "Wallpaper"]

    /// Tops of app windows lower down the screen that little Claude can stand on: the parts not hidden
    /// by a window in front (`windows` is front to back, as `CGWindowListCopyWindowInfo` lists them),
    /// with room above for him. This app's own normal windows (Settings) count like any other;
    /// its overlay panels (little Claude's and the notch's) neither hide edges nor are any.
    ///
    /// - Parameters:
    ///   - screen: the screen's frame in global CG coordinates (origin top-left).
    ///   - menuBarHeight: height of the menu bar in points; windows right under it are `topSpans` instead.
    ///   - clearance: room above the edge that must be free, in points.
    ///   - minWidth: narrower visible pieces are left out.
    ///   - bottomMargin: edges this close to the bottom of the screen (the Dock) are left out.
    /// - Returns: perches in points from the screen's top-left corner, from the top down.
    public static func perches(screen: CGRect,
                               windows: [WindowSnapshot],
                               menuBarHeight: Double,
                               ownPID: Int32,
                               clearance: Double = 30,
                               minWidth: Double = 60,
                               bottomMargin: Double = 90) -> [MascotPerch] {
        let originX = Double(screen.minX), originY = Double(screen.minY)
        let width = Double(screen.width)
        let highest = menuBarHeight + clearance + 10
        let lowest = Double(screen.height) - bottomMargin
        let screenArea = Double(screen.width * screen.height)
        var result: [MascotPerch] = []
        for (index, window) in windows.enumerated() where isAppWindow(window, on: screen, ownPID: ownPID, includeOwn: true) {
            let top = Double(window.bounds.minY) - originY
            guard top >= highest, top <= lowest else { continue }
            let left = max(0, Double(window.bounds.minX) - originX)
            let right = min(width, Double(window.bounds.maxX) - originX)
            guard left < right else { continue }
            var pieces = [left...right]
            for front in windows[..<index] {
                // Our own overlay panels float above everything and are see-through; our own windows are not.
                guard front.alpha > 0.01, front.layer >= 0, front.ownerPID != ownPID || front.layer == 0 else { continue }
                if let owner = front.ownerName, transparentOwners.contains(owner) { continue }
                // Overlays across the whole screen above the windows (like this app's own) are see-through.
                if front.layer > 0 && Double(front.bounds.width * front.bounds.height) >= screenArea * 0.9 { continue }
                let frontTop = Double(front.bounds.minY) - originY
                let frontBottom = Double(front.bounds.maxY) - originY
                guard frontTop < top + 4, frontBottom > top - clearance else { continue }
                let a = Double(front.bounds.minX) - originX, b = Double(front.bounds.maxX) - originX
                pieces = pieces.flatMap { subtract(a...b, from: $0) }
                if pieces.isEmpty { break }
            }
            for piece in pieces where piece.upperBound - piece.lowerBound >= minWidth {
                result.append(MascotPerch(y: top, span: piece))
            }
        }
        result.sort { $0.y != $1.y ? $0.y < $1.y : $0.span.lowerBound < $1.span.lowerBound }
        return result
    }

    /// `range` without `cut`: nothing, one piece or two.
    static func subtract(_ cut: ClosedRange<Double>, from range: ClosedRange<Double>) -> [ClosedRange<Double>] {
        guard cut.upperBound > range.lowerBound, cut.lowerBound < range.upperBound else { return [range] }
        var pieces: [ClosedRange<Double>] = []
        if cut.lowerBound > range.lowerBound { pieces.append(range.lowerBound...cut.lowerBound) }
        if cut.upperBound < range.upperBound { pieces.append(cut.upperBound...range.upperBound) }
        return pieces
    }
}

/// Tells whether an app is a game, from what its bundle says about itself.
public enum GameDetector {
    /// Game launchers: having one in front counts as gaming too.
    public static let launcherBundleIDs: Set<String> = [
        "com.valvesoftware.steam", "com.epicgames.epicgameslauncher", "com.gog.galaxy",
    ]

    /// `LSApplicationCategoryType` is games or one of its kinds (`public.app-category.action-games` …).
    public static func isGameCategory(_ category: String?) -> Bool {
        guard let category = category?.lowercased() else { return false }
        return category == "public.app-category.games"
            || (category.hasPrefix("public.app-category.") && category.hasSuffix("-games"))
    }

    /// - Parameters:
    ///   - category: the bundle's `LSApplicationCategoryType`.
    ///   - bundleID: the bundle identifier.
    ///   - bundlePath: where the app is, to spot games installed through Steam.
    public static func isGame(category: String?, bundleID: String?, bundlePath: String?) -> Bool {
        if isGameCategory(category) { return true }
        if let id = bundleID?.lowercased(), launcherBundleIDs.contains(id) { return true }
        if let path = bundlePath?.lowercased(), path.contains("/steam/steamapps/") { return true }
        return false
    }
}
