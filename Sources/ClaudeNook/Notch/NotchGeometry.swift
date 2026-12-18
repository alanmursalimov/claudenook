import AppKit

/// Where the notch is, in global Cocoa coordinates (origin bottom-left of the primary screen).
struct NotchGeometry: Equatable {
    var screenFrame: NSRect
    var notchRect: NSRect
    var hasNotch: Bool
    /// Height of the menu bar (on notched Macs this matches the notch).
    var menuBarHeight: CGFloat
    /// Height of the area the notch blocks (0 without a notch).
    var safeTop: CGFloat
    var displayID: CGDirectDisplayID

    static let fallbackNotchWidth: CGFloat = 190

    /// The built-in notched screen if there is one, else the main screen.
    static func targetScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func detect() -> NotchGeometry {
        guard let screen = targetScreen() else {
            let frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
            return NotchGeometry(screenFrame: frame,
                                 notchRect: NSRect(x: 625, y: 876, width: fallbackNotchWidth, height: 24),
                                 hasNotch: false, menuBarHeight: 24, safeTop: 0, displayID: 0)
        }
        let frame = screen.frame
        let safeTop = screen.safeAreaInsets.top
        var menuBar = frame.maxY - screen.visibleFrame.maxY
        if menuBar <= 0 { menuBar = safeTop > 0 ? safeTop : 24 }
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0

        if safeTop > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            // Use widths only: avoids any doubt about which coordinate space the areas are in.
            let width = frame.width - left.width - right.width
            let rect = NSRect(x: frame.minX + left.width, y: frame.maxY - safeTop, width: width, height: safeTop)
            return NotchGeometry(screenFrame: frame, notchRect: rect, hasNotch: true,
                                 menuBarHeight: max(menuBar, safeTop), safeTop: safeTop, displayID: displayID)
        }

        let rect = NSRect(x: frame.midX - fallbackNotchWidth / 2, y: frame.maxY - menuBar,
                          width: fallbackNotchWidth, height: menuBar)
        return NotchGeometry(screenFrame: frame, notchRect: rect, hasNotch: false,
                             menuBarHeight: menuBar, safeTop: 0, displayID: displayID)
    }

    /// The screen frame in CoreGraphics global coordinates (origin top-left of the primary screen),
    /// which is what `CGWindowListCopyWindowInfo` uses.
    var screenFrameCG: CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screenFrame.height
        return CGRect(x: screenFrame.minX, y: primaryHeight - screenFrame.maxY,
                      width: screenFrame.width, height: screenFrame.height)
    }
}
