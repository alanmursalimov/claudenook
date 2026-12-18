// Draws the app icon (little Claude on a warm dark tile) and writes an .icns file.
// Usage: swift scripts/make-icon.swift <output.icns>
import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"
let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ClaudeNook.iconset")
try? fm.removeItem(at: iconset)
try! fm.createDirectory(at: iconset, withIntermediateDirectories: true)

let body = NSColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1)
let shade = NSColor(red: 0.710, green: 0.341, blue: 0.227, alpha: 1)
let eye = NSColor(white: 0.07, alpha: 1)
let tileTop = NSColor(red: 0.20, green: 0.19, blue: 0.18, alpha: 1)
let tileBottom = NSColor(red: 0.10, green: 0.10, blue: 0.09, alpha: 1)

// Same grid as the in-app sprite: 13 × 8.
let grid = [
    "..ooooooooo..",
    "..ooeoooeoo..",
    "..ooeoooeoo..",
    "ooooooooooooo",
    "..ooooooooo..",
    "..sssssssss..",
    "..o.o...o.o..",
    "..o.o...o.o..",
]

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(size)
    let inset = s * 0.09
    let tile = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let path = NSBezierPath(roundedRect: tile, xRadius: s * 0.2, yRadius: s * 0.2)
    NSGradient(starting: tileTop, ending: tileBottom)!.draw(in: path, angle: -90)

    let p = floor(tile.width / 17)
    let width = CGFloat(13) * p, height = CGFloat(8) * p
    let originX = round(tile.midX - width / 2)
    let originY = round(tile.midY - height / 2)
    for (row, line) in grid.enumerated() {
        for (col, char) in line.enumerated() {
            let color: NSColor
            switch char {
            case "o": color = body
            case "s": color = shade
            case "e": color = eye
            default: continue
            }
            color.setFill()
            NSRect(x: originX + CGFloat(col) * p, y: originY + height - CGFloat(row + 1) * p, width: p, height: p).fill()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", output]
try! task.run()
task.waitUntilExit()
exit(task.terminationStatus)
