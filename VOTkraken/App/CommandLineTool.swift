import AppKit

/// The `votkraken` command, which opens a repository from the terminal.
enum CommandLineTool {
    static let name = "votkraken"

    static func script(bundleID: String) -> String {
        """
        #!/bin/sh
        # votkraken [folder]: opens a repository in VOTkraken.
        exec open -b \(bundleID) "${1:-.}"

        """
    }

    /// Writes the command in the first of `folders` that exists and can be written.
    static func install(in folders: [String] = ["/opt/homebrew/bin", "/usr/local/bin"],
                        bundleID: String = Bundle.main.bundleIdentifier ?? "") throws -> URL {
        let files = FileManager.default
        guard let folder = folders.first(where: { files.isWritableFile(atPath: $0) }) else { throw InstallError.noFolder }
        let url = URL(fileURLWithPath: folder).appendingPathComponent(name)
        // Someone else's command with the same name stays.
        if files.fileExists(atPath: url.path), (try? String(contentsOf: url, encoding: .utf8))?.contains("in VOTkraken") != true {
            throw InstallError.taken(url.path)
        }
        try Data(script(bundleID: bundleID).utf8).write(to: url, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    enum InstallError: LocalizedError, Equatable {
        case noFolder, taken(String)

        var errorDescription: String? {
            switch self {
            case .noFolder: tr("No hay ninguna carpeta de comandos donde se pueda escribir sin permisos de administrador (/opt/homebrew/bin o /usr/local/bin).")
            case .taken(let path): tr("Ya hay otro comando en \(path).")
            }
        }
    }

    @MainActor static func installAndTell() {
        let alert = NSAlert()
        do {
            let url = try install()
            alert.messageText = tr("Comando instalado")
            alert.informativeText = tr("Escribe «\(name) .» en la terminal para abrir la carpeta en la que estás.\n\n\(url.path)")
        } catch {
            alert.alertStyle = .warning
            alert.messageText = tr("No se pudo instalar el comando")
            alert.informativeText = error.localizedDescription
        }
        alert.runModal()
    }
}
