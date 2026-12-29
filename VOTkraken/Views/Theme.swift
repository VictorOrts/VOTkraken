import SwiftUI

enum Theme {
    static let background = Color(dark: 0x161927, light: 0xFBFBFD)
    static let panel = Color(dark: 0x1D2133, light: 0xF1F2F5)
    static let raised = Color(dark: 0x2B3149, light: 0xE3E6EB)
    /// Main text and lines drawn by hand; the opposite of the background.
    static let ink = Color(dark: 0xFFFFFF, light: 0x16181D)
    static let sidebar = Color(dark: 0x191C2D, light: 0xF4F5F8)
    static let border = ink.opacity(0.1)
    // These can be read as small text on any of the backgrounds above, and on a light coat of themselves (4.5 to 1).
    static let accent = Color(dark: 0x22CBDC, light: 0x086874)
    /// Behind white text; the accent is too bright for that.
    static let button = Color(dark: 0x0E7F90, light: 0x087583)
    /// Behind white text, for what cannot be undone easily.
    static let destructive = Color(dark: 0xB83A48, light: 0xC9303D)
    static let added = Color(dark: 0x4FD694, light: 0x156C40)
    static let removed = Color(dark: 0xFF7582, light: 0xAF2A35)
    static let warning = Color(dark: 0xFFBE55, light: 0x895200)
    static let neutral = Color(dark: 0x959EB7, light: 0x57606F)
    // Only to tell things apart; they do not mean that something is right or wrong.
    static let blue = Color(dark: 0x6AA6FF, light: 0x225BB9)
    static let violet = Color(dark: 0xB592FF, light: 0x6542CF)
    static let pink = Color(dark: 0xFF7EB8, light: 0xA62D6E)
    static let orange = Color(dark: 0xFF9D66, light: 0x9B450D)
    static let yellow = Color(dark: 0xF5D04E, light: 0x775B00)

    enum Code {
        static let comment = Color(dark: 0x969FAC, light: 0x59606D)
        static let string = Color(dark: 0xE8A66B, light: 0x9B440A)
        static let keyword = Color(dark: 0xE57FC0, light: 0xA52287)
        static let type = Color(dark: 0x7CC7E8, light: 0x19648C)
        static let number = Color(dark: 0xB9A5F5, light: 0x5A3FC0)
    }

    private static let lanes: [Color] = [
        0x17B8C8, 0xA970FF, 0xE5569B, 0xF0883E, 0x4CC38A, 0x4C8DFF, 0xE3C341, 0xF2606A,
    ].map(Color.init(hex:))

    private static let people: [Color] = [
        0x2F8FB5, 0x8A63D2, 0xC2517F, 0xC9742B, 0x3D9A6B, 0x4B74D6, 0xA8872A, 0xB9524F,
    ].map(Color.init(hex:))

    /// Swift's own hash changes on every launch.
    static func person(_ name: String) -> Color {
        people[Int(name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } >> 8) % people.count]
    }

    /// The same label always gets the same colour. Without red or green, which would seem to say something.
    static func label(_ name: String) -> Color {
        let colors = [blue, violet, pink, orange, yellow, accent]
        return colors[Int(name.lowercased().utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } >> 8) % colors.count]
    }

    static func lane(_ index: Int) -> Color { lanes[index % lanes.count] }
}

enum Appearance: String, CaseIterable {
    case system = "Sistema", light = "Claro", dark = "Oscuro"
    static let defaultsKey = "appearance"

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension Color {
    init(dark: UInt32, light: UInt32) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(Color(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light))
        })
    }

    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension Workspace {
    /// Each screen has its own, the same everywhere it is named.
    var color: Color {
        switch self {
        case .changes: Theme.orange
        case .graph: Theme.accent
        case .codemap: Theme.violet
        case .review: Theme.pink
        case .pullRequests: Theme.blue
        case .issues: Theme.added
        }
    }
}

extension ChangeKind {
    var color: Color {
        switch self {
        case .added, .untracked: Theme.added
        case .deleted: Theme.removed
        case .conflicted: Theme.warning
        case .renamed, .copied: Theme.violet
        case .modified, .typeChanged: Theme.yellow
        }
    }

    var symbol: String {
        switch self {
        case .added, .untracked: "plus"
        case .deleted: "minus"
        case .conflicted: "exclamationmark.triangle.fill"
        case .renamed, .copied: "arrow.right"
        case .modified, .typeChanged: "pencil"
        }
    }

    var label: String {
        switch self {
        case .added: tr("Añadido")
        case .untracked: tr("Sin seguimiento")
        case .deleted: tr("Eliminado")
        case .conflicted: tr("En conflicto")
        case .renamed: tr("Renombrado")
        case .copied: tr("Copiado")
        case .modified: tr("Modificado")
        case .typeChanged: tr("Tipo cambiado")
        }
    }
}

extension String {
    var initials: String {
        split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
}

/// "1 archivo", "3 archivos"
func fileCount(_ count: Int) -> String { count == 1 ? tr("1 archivo") : tr("\(count) archivos") }
