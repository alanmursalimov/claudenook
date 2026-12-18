import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// A file that goes along with a chat message (a screenshot, a picked file, a pasted image).
struct Attachment: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let name: String
    let isImage: Bool
    /// Small preview for images (nil for other files, or images ImageIO can't read).
    let thumbnail: NSImage?

    init(url: URL) {
        self.url = url
        name = url.lastPathComponent
        isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
        thumbnail = isImage ? Attachments.thumbnail(for: url) : nil
    }

    static func == (lhs: Attachment, rhs: Attachment) -> Bool {
        lhs.id == rhs.id && lhs.url == rhs.url
    }
}

/// Where attachments live and how files get there.
enum Attachments {
    /// Files up to this size are copied next to the chat; bigger ones are referenced where they are.
    static let copyLimit = 25 * 1024 * 1024

    /// Inside the CLI's working folder, so Claude can read them without asking for permission.
    static var directory: URL {
        ClaudeCLIClient.chatDirectory.appendingPathComponent("attachments", isDirectory: true)
    }

    @discardableResult
    static func ensureDirectory() throws -> URL {
        let dir = directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// "Screenshot-2026-12-18-143012.png" (no spaces: it ends up in the prompt).
    static func timestampedName(_ base: String, ext: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "\(base)-\(formatter.string(from: Date())).\(ext)"
    }

    /// A free file name in the attachments folder ("name.ext", "name-2.ext", ...).
    static func uniqueURL(named name: String) throws -> URL {
        let dir = try ensureDirectory()
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
            candidate = dir.appendingPathComponent(next)
            n += 1
        }
        return candidate
    }

    /// Copies a picked file into the attachments folder, or keeps its path if it's large.
    static func importFile(_ url: URL) throws -> Attachment {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= copyLimit else { return Attachment(url: url) }
        let destination = try uniqueURL(named: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: destination)
        return Attachment(url: destination)
    }

    static func isInChatDirectory(_ url: URL) -> Bool {
        let root = ClaudeCLIClient.chatDirectory.standardizedFileURL.path
        return url.standardizedFileURL.path.hasPrefix(root + "/")
    }

    /// How the prompt names the file.
    static func promptPath(for url: URL) -> String {
        // Absolute: the Read tool wants full paths. Our copies still sit inside the chat's folder.
        url.standardizedFileURL.path
    }

    /// Deletes a file only if it's one of our own copies.
    static func deleteCopy(_ url: URL) {
        let dir = directory.standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(dir) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func thumbnail(for url: URL, maxPixels: Int = 240) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    static var pasteboardHasImage: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Saves the image on the clipboard as a PNG attachment.
    static func pastedImage() throws -> Attachment? {
        let pasteboard = NSPasteboard.general
        let data: Data?
        if let png = pasteboard.data(forType: .png) {
            data = png
        } else if let image = NSImage(pasteboard: pasteboard) {
            data = pngData(image)
        } else {
            data = nil
        }
        guard let data else { return nil }
        let url = try uniqueURL(named: timestampedName("Pasted-image", ext: "png"))
        try data.write(to: url)
        return Attachment(url: url)
    }
}

// MARK: - Screen capture

enum ScreenCapture {
    /// A display, numbered the way `screencapture -D` counts them (1 = main display).
    struct Display: Identifiable, Hashable {
        let id: Int
        let name: String
    }

    static let permissionMessage = "ClaudeNook needs Screen Recording permission: System Settings → Privacy & Security → Screen Recording"
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    static func displays() -> [Display] {
        let active = activeDisplayIDs()
        var seen: [String: Int] = [:]
        var result: [Display] = []
        for (offset, screen) in NSScreen.screens.enumerated() {
            let index: Int
            if let id = displayID(of: screen), let position = active.firstIndex(of: id) {
                index = position + 1
            } else {
                index = offset + 1 // NSScreen.screens also starts with the main display
            }
            var name = screen.localizedName
            seen[name, default: 0] += 1
            if let count = seen[name], count > 1 { name += " (\(count))" }
            result.append(Display(id: index, name: name))
        }
        return result.sorted { $0.id < $1.id }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber else { return nil }
        return CGDirectDisplayID(number.uint32Value)
    }

    private static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// Closes the notch (so it isn't in the picture), runs `screencapture`, and calls back on the
    /// main queue with the PNG, or nil when nothing was captured (no permission, or Esc in area mode).
    static func capture(display: Int?, interactive: Bool, completion: @escaping (URL?) -> Void) {
        guard let file = try? Attachments.uniqueURL(named: Attachments.timestampedName("Screenshot", ext: "png")) else {
            completion(nil)
            return
        }
        if !interactive && !CGPreflightScreenCaptureAccess() {
            // Shows the system prompt the first time; later it's up to System Settings.
            _ = CGRequestScreenCaptureAccess()
        }
        AppModel.shared.notch.close()
        // Let the close animation finish first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                var arguments = ["-x"]
                if interactive {
                    arguments.append("-i")
                } else {
                    arguments += ["-D", String(display ?? 1)]
                }
                arguments.append(file.path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {}
                let captured = FileManager.default.fileExists(atPath: file.path)
                DispatchQueue.main.async { completion(captured ? file : nil) }
            }
        }
    }
}

// MARK: - The "+" menu's actions

enum AttachmentActions {
    /// Reopens the chat with the cursor at the end of the input.
    static func reopenChat() {
        let notch = AppModel.shared.notch!
        notch.open(mode: .claude, focusInput: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            // A freshly focused field selects all its text; typing would replace it.
            if let editor = notch.panel.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
            }
        }
    }

    /// Code chat: screenshot of a display (or a dragged area) as an attachment.
    static func shareScreen(display: Int?, interactive: Bool, chat: ChatModel) {
        ScreenCapture.capture(display: display, interactive: interactive) { url in
            reopenChat()
            if let url {
                chat.addAttachment(Attachment(url: url))
                if !interactive && !CGPreflightScreenCaptureAccess() {
                    chat.showError("If the screenshot only shows your wallpaper: " + ScreenCapture.permissionMessage)
                }
            } else if !interactive {
                // Esc in area mode isn't an error; a missing full-screen capture is (almost always) permission.
                chat.showError(ScreenCapture.permissionMessage)
                NSWorkspace.shared.open(ScreenCapture.settingsURL)
            }
        }
    }

    static func addFiles(chat: ChatModel) {
        // After the menu has closed.
        DispatchQueue.main.async {
            AppModel.shared.notch.close()
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.message = "Choose files for Claude to read"
            panel.prompt = "Attach"
            // The notch panel never activates the app; the open panel needs it.
            NSApp.activate(ignoringOtherApps: true)
            let response = panel.runModal()
            let urls = panel.urls
            reopenChat()
            guard response == .OK else { return }
            for url in urls {
                do {
                    chat.addAttachment(try Attachments.importFile(url))
                } catch {
                    chat.showError("Couldn't attach \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
    }

    static func pasteImage(chat: ChatModel) {
        do {
            if let attachment = try Attachments.pastedImage() {
                chat.addAttachment(attachment)
            }
        } catch {
            chat.showError("Couldn't paste the image: \(error.localizedDescription)")
        }
        reopenChat()
    }

    /// claude.ai: screenshot → clipboard → paste into the page's composer.
    static func shareScreenToWeb(display: Int?) {
        ScreenCapture.capture(display: display, interactive: false) { url in
            AppModel.shared.notch.open(mode: .claude, focusInput: true)
            guard let url, let data = try? Data(contentsOf: url) else {
                NSWorkspace.shared.open(ScreenCapture.settingsURL)
                return
            }
            let item = NSPasteboardItem()
            item.setData(data, forType: .png)
            if let tiff = NSImage(data: data)?.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([item])
            // Give the notch time to open and the page time to take focus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                WebChatController.shared.pasteIntoComposer()
            }
        }
    }
}

// MARK: - Skills

/// Skills from ~/.claude/skills/*/SKILL.md and commands from ~/.claude/commands/*.md.
enum SkillCatalog {
    struct Entry: Identifiable, Equatable {
        enum Kind { case skill, command }
        var id: String { "\(kind == .skill ? "s" : "c"):\(name)" }
        let name: String
        let description: String
        let kind: Kind
    }

    static func load() -> [Entry] {
        let fm = FileManager.default
        let claude = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        var entries: [Entry] = []

        let skillsDir = claude.appendingPathComponent("skills", isDirectory: true)
        let skillFolders = (try? fm.contentsOfDirectory(at: skillsDir, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles])) ?? []
        for folder in skillFolders {
            let file = folder.appendingPathComponent("SKILL.md")
            guard let text = read(file) else { continue }
            let meta = frontmatter(text).fields
            let name = nonEmpty(meta["name"]) ?? folder.lastPathComponent
            entries.append(Entry(name: name, description: meta["description"] ?? "", kind: .skill))
        }

        let commandsDir = claude.appendingPathComponent("commands", isDirectory: true)
        let commandFiles = (try? fm.contentsOfDirectory(at: commandsDir, includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles])) ?? []
        for file in commandFiles where file.pathExtension.lowercased() == "md" {
            guard let text = read(file) else { continue }
            let parsed = frontmatter(text)
            let description = nonEmpty(parsed.fields["description"]) ?? firstLine(parsed.body)
            entries.append(Entry(name: file.deletingPathExtension().lastPathComponent,
                                 description: description, kind: .command))
        }

        let skills = entries.filter { $0.kind == .skill }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let commands = entries.filter { $0.kind == .command }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return skills + commands
    }

    private static func read(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data.prefix(16_000), as: UTF8.self)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func firstLine(_ body: String) -> String {
        for line in body.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let text = String(trimmed.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            return String(text.prefix(200))
        }
        return ""
    }

    /// Minimal YAML frontmatter: `key: value` lines, quoted values and `>` / `|` blocks.
    static func frontmatter(_ text: String) -> (fields: [String: String], body: String) {
        var lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return ([:], text) }
        lines.removeFirst()
        guard let end = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else {
            return ([:], text)
        }
        let header = Array(lines[..<end])
        let body = lines[(end + 1)...].joined(separator: "\n")
        var fields: [String: String] = [:]
        var i = 0
        while i < header.count {
            let line = header[i]
            i += 1
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if [">", "|", ">-", "|-", ">+", "|+"].contains(value) || value.isEmpty {
                var parts: [String] = []
                while i < header.count, header[i].hasPrefix(" ") || header[i].hasPrefix("\t") {
                    parts.append(header[i].trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                value = parts.joined(separator: " ")
            }
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            fields[key] = value
        }
        return (fields, body)
    }
}
