import SwiftUI

enum Theme {
    static let background = Color(hex: 0x1B1D23)
    static let panel = Color(hex: 0x22252D)
    static let raised = Color(hex: 0x2D313B)
    static let border = Color.white.opacity(0.08)
    static let accent = Color(hex: 0x17B8C8)
    static let added = Color(hex: 0x4CC38A)
    static let removed = Color(hex: 0xF2707A)
    static let warning = Color(hex: 0xF0B450)

    private static let lanes: [Color] = [
        0x17B8C8, 0xA970FF, 0xE5569B, 0xF0883E, 0x4CC38A, 0x4C8DFF, 0xE3C341, 0xF2606A,
    ].map(Color.init(hex:))

    static func lane(_ index: Int) -> Color { lanes[index % lanes.count] }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension ChangeKind {
    var color: Color {
        switch self {
        case .added, .untracked: Theme.added
        case .deleted: Theme.removed
        case .conflicted: Theme.warning
        case .renamed, .copied: Color(hex: 0xA98BFF)
        case .modified, .typeChanged: Color(hex: 0xE3C341)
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
        case .added: "Añadido"
        case .untracked: "Sin seguimiento"
        case .deleted: "Eliminado"
        case .conflicted: "En conflicto"
        case .renamed: "Renombrado"
        case .copied: "Copiado"
        case .modified: "Modificado"
        case .typeChanged: "Tipo cambiado"
        }
    }
}

extension String {
    var initials: String {
        split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
}

/// "1 archivo", "3 archivos"
func fileCount(_ count: Int) -> String { count == 1 ? "1 archivo" : "\(count) archivos" }
