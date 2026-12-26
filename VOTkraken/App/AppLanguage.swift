import AppKit

/// The language of the app, apart from the one of the system. macOS reads it only when the app starts.
enum AppLanguage: String, CaseIterable {
    case system = "", spanish = "es", english = "en"

    static let defaultsKey = "language"
    /// The one in use until the app starts again.
    @MainActor static let atLaunch = UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppLanguage.init) ?? .system
    @MainActor static var opensAgain = false

    var title: String {
        switch self {
        case .system: tr("El del sistema")
        case .spanish: "Español"
        case .english: "English"
        }
    }

    func apply(to defaults: UserDefaults = .standard) {
        if self == .system { defaults.removeObject(forKey: "AppleLanguages") } else { defaults.set([rawValue], forKey: "AppleLanguages") }
    }

    /// Quits the usual way, so work in progress still gets its warning.
    @MainActor static func restart() {
        opensAgain = true
        NSApp.terminate(nil)
        opensAgain = false // Only reached when the user preferred to wait.
    }

    /// Opens the app once this process is gone; before that, macOS would only bring this one to the front.
    static func openAfterQuitting() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 $1 2>/dev/null; do sleep 0.1; done; open \"$2\"", "sh",
                             String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? process.run()
    }
}
