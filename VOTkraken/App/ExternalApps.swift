import AppKit
import UniformTypeIdentifiers

/// Editors and terminals installed on this Mac.
struct ExternalApp: Identifiable, Hashable {
    let id: String
    let name: String

    static let editorKey = "editorBundleID"
    static let terminalKey = "terminalBundleID"
    static let diffToolKey = "diffTool"

    static let editors = [
        ExternalApp(id: "com.apple.dt.Xcode", name: "Xcode"),
        ExternalApp(id: "com.microsoft.VSCode", name: "Visual Studio Code"),
        ExternalApp(id: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        ExternalApp(id: "dev.zed.Zed", name: "Zed"),
        ExternalApp(id: "com.sublimetext.4", name: "Sublime Text"),
        ExternalApp(id: "com.panic.Nova", name: "Nova"),
        ExternalApp(id: "com.barebones.bbedit", name: "BBEdit"),
    ].filter(\.isInstalled)

    static let terminals = [
        ExternalApp(id: "com.apple.Terminal", name: "Terminal"),
        ExternalApp(id: "com.googlecode.iterm2", name: "iTerm"),
        ExternalApp(id: "com.mitchellh.ghostty", name: "Ghostty"),
        ExternalApp(id: "dev.warp.Warp-Stable", name: "Warp"),
    ].filter(\.isInstalled)

    /// Names that `git difftool` understands. Empty means the user's git configuration.
    static let ownDiffTool = "votkraken"
    private static let otherDiffTools = [("opendiff", "FileMerge"), ("kaleidoscope", "Kaleidoscope"), ("bc", "Beyond Compare"), ("p4merge", "P4Merge")]

    /// Those that git can open on this Mac. The chosen one stays even if it is gone, so the setting never looks empty.
    static func diffTools(chosen: String, isThere: (String) -> Bool = hasDiffTool) -> [(id: String, name: String)] {
        let others = otherDiffTools.compactMap { id, name -> (id: String, name: String)? in
            isThere(id) ? (id, name) : id == chosen ? (id, tr("\(name) (no está)")) : nil
        }
        return [(ownDiffTool, tr("Tentáculo"))] + others + [("", tr("La configurada en git"))]
    }

    /// Git runs their command, which some apps only install when asked to.
    static func hasDiffTool(_ id: String) -> Bool {
        // `/usr/bin/opendiff` is always there, but without Xcode it does nothing.
        if id == "opendiff" { return ExternalApp(id: "com.apple.FileMerge", name: "FileMerge").isInstalled }
        let commands = ["kaleidoscope": ["ksdiff"], "bc": ["bcomp", "bcompare"], "p4merge": ["p4merge"]][id] ?? []
        return commands.contains { command in
            ["/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"].contains { FileManager.default.isExecutableFile(atPath: $0 + command) }
        }
    }

    private var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
    private var isInstalled: Bool { url != nil }

    @MainActor static func openInEditor(_ url: URL) {
        let id = UserDefaults.standard.string(forKey: editorKey) ?? ""
        if let app = editors.first(where: { $0.id == id })?.url {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        switch wayToOpen(url) {
        case .app(let app): NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case .text: openText(url)
        case .finder: NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    enum WayToOpen: Equatable { case app(URL), text, finder }

    /// The app of its type only when that shows the file. For others opening means running or installing it, and
    /// files of a repository may come from anyone: scripts for Terminal, installers, profiles, Java programs…
    static func wayToOpen(_ url: URL) -> WayToOpen {
        let file = url.resolvingSymlinksInPath()
        let values = try? file.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey])
        guard values?.isRegularFile == true else { return .finder }
        if let app = NSWorkspace.shared.urlForApplication(toOpen: file), !isTerminal(app) {
            let documents: [UTType] = [.image, .pdf, .audiovisualContent, .spreadsheet, .presentation, .rtf]
                + ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc"].compactMap { UTType($0) }
            if let type = values?.contentType, documents.contains(where: type.conforms) { return .app(app) }
            if NSWorkspace.shared.urlsForApplications(toOpen: .plainText).contains(app) { return .app(app) }
        }
        return isText(file) ? .text : .finder
    }

    /// Terminals say in their description that they run the documents they open.
    private static func isTerminal(_ app: URL) -> Bool {
        let types = Bundle(url: app)?.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        return types.contains { $0["CFBundleTypeRole"] as? String == "Shell" }
    }

    /// As git decides it: without a zero byte at the beginning.
    private static func isText(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 8000))?.contains(0) != true
    }

    /// For files without extension, which macOS may not know how to open: falls back to TextEdit.
    @MainActor static func openText(_ url: URL) {
        let id = UserDefaults.standard.string(forKey: editorKey) ?? ""
        guard let app = editors.first(where: { $0.id == id })?.url
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor static func openInTerminal(_ folder: URL) {
        let id = UserDefaults.standard.string(forKey: terminalKey) ?? ""
        guard let app = (terminals.first { $0.id == id } ?? terminals.first)?.url else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A shell script the user can run on any repository.
struct CustomCommand: Identifiable, Codable, Hashable {
    var id = UUID()
    var name = ""
    var script = ""

    static let defaultsKey = "customCommands"
    static var all: [CustomCommand] {
        UserDefaults.standard.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode([CustomCommand].self, from: $0) } ?? []
    }
    static func save(_ commands: [CustomCommand]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(commands), forKey: defaultsKey)
    }
}
