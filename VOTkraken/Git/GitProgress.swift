import Foundation

/// The runner asks git for English, which is what the app can read. What reaches the user goes in their language.
enum GitProgress {
    /// "remote: Counting objects:  42% (3/7)" becomes "Contando objetos: 42% (3/7)". Anything else stays as it is.
    static func text(_ line: String) -> String {
        let own = line.dropping(prefix: "remote: ") ?? line
        guard let colon = own.firstIndex(of: ":"), let phase = title(own[..<colon]) else { return line }
        let rest = own[own.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return "\(phase): \(rest.hasSuffix(", done.") ? String(rest.dropLast(7)) : rest)"
    }

    private static func title(_ phase: Substring) -> String? {
        switch phase {
        case "Enumerating objects": tr("Preparando objetos")
        case "Counting objects": tr("Contando objetos")
        case "Compressing objects": tr("Comprimiendo objetos")
        case "Receiving objects": tr("Recibiendo objetos")
        case "Writing objects": tr("Enviando objetos")
        case "Resolving deltas": tr("Resolviendo diferencias")
        case "Updating files": tr("Escribiendo archivos")
        case "Filtering content": tr("Descargando contenido")
        default: nil
        }
    }
}
