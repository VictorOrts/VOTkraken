import SwiftUI
import UserNotifications

@main
enum Main {
    @MainActor static func main() {
        if !GitCredentialHelper.runIfAsked() { VOTkrakenApp.main() }
    }
}

struct VOTkrakenApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app = AppModel()
    /// Observed so the menu follows Settings.
    @AppStorage(CustomCommand.defaultsKey) private var commandData = Data()
    @AppStorage(Appearance.defaultsKey) private var appearance = Appearance.dark

    var body: some Scene {
        Window("VOTkraken", id: "main") {
            RootView()
                .environment(app)
                .preferredColorScheme(appearance.scheme)
                .tint(Theme.accent)
                .frame(minWidth: 1000, minHeight: 600)
                .task {
                    // First the last session, so that a folder opened from outside ends up in front.
                    await app.openLaunchRepository()
                    delegate.app = app
                }
        }
        .defaultSize(width: 1400, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Abrir repositorio…") { app.chooseRepository() }
                    .keyboardShortcut("o")
                Menu("Abrir reciente") {
                    ForEach(app.recents, id: \.self) { path in
                        Button((path as NSString).abbreviatingWithTildeInPath) { Task { await app.open(URL(fileURLWithPath: path)) } }
                    }
                }
                .disabled(app.recents.isEmpty)
                Button("Reabrir pestaña cerrada") { app.reopenClosed() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(!app.canReopen)
                Button("Inicializar una carpeta…") { app.initializeRepository() }
                    .keyboardShortcut("n")
                Button("Clonar repositorio…") { app.isCloning = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Cerrar pestaña") { app.closeSelected() }
                    .keyboardShortcut("w")
                    .disabled(app.selected == nil)
            }
            CommandGroup(after: .appSettings) {
                Button("Instalar el comando votkraken…") { CommandLineTool.installAndTell() }
            }
            CommandGroup(before: .sidebar) {
                ForEach(Array(Workspace.allCases.enumerated()), id: \.element) { index, section in
                    Button(tr(title: section.rawValue)) { run { await $0.setWorkspace(section) } }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
                .disabled(app.selected == nil)
                Divider()
                PanelLayout()
            }
            CommandMenu("Repositorio") {
                Group {
                    Button("Paleta de comandos…") { app.selected?.showsPalette = true }.keyboardShortcut("k")
                    Button("Actualizar") { run { await $0.refresh() } }.keyboardShortcut("r")
                    Divider()
                    Button("Fetch") { run { await $0.fetch() } }.keyboardShortcut("f", modifiers: [.command, .shift])
                    Button("Pull") { run { await $0.pull() } }.keyboardShortcut("l", modifiers: [.command, .shift])
                    Button("Push") { run { await $0.push() } }.keyboardShortcut("p", modifiers: [.command, .shift])
                    Button("Force push…") { run { await $0.confirmForcePush() } }
                    Divider()
                    Button("Preparar o quitar el archivo abierto") { run { await $0.toggleStagingOfSelectedFile() } }
                        .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(app.selected?.canToggleStaging != true)
                    Divider()
                    Button("Deshacer acción de git") { run { await $0.undo() } }
                        .keyboardShortcut("z", modifiers: [.command, .option])
                    Button("Rehacer acción de git") { run { await $0.redo() } }
                        .keyboardShortcut("z", modifiers: [.command, .option, .shift])
                    Divider()
                    Button("Guardar stash…") { app.selected?.sheet = .stash }
                    Button("Nuevo worktree…") { app.selected?.sheet = .worktree }.disabled(app.selected?.status.headHash == nil)
                    Button("Publicar en GitHub o GitLab…") { app.selected?.sheet = .publish }.disabled(app.selected?.remotes.isEmpty == false)
                    Button("Git Flow…") { app.selected?.sheet = .gitFlow }
                    Button("Ramas apiladas…") { app.selected?.sheet = .stack }
                    Button("Comparar dos archivos…") { app.selected?.sheet = .compare(with: nil) }
                    Button("Comparar carpetas o ramas…") { app.selected?.sheet = .compareFolders }
                    Button("Estadísticas…") { app.selected?.sheet = .statistics }
                    Button("Notas de la versión…") { app.selected?.sheet = .notes(of: nil) }.disabled(app.selected?.status.headHash == nil)
                    Button("Qué se descarga…") { app.selected?.sheet = .partial }
                    Button("Git LFS…") { app.selected?.sheet = .lfs }
                    Menu("Parches") {
                        Button("Aplicar desde un archivo…") { run { await $0.applyPatch(fromClipboard: false) } }
                        Button("Aplicar desde el portapapeles") { run { await $0.applyPatch(fromClipboard: true) } }
                    }
                    Button("Recuperar trabajo…") { app.selected?.sheet = .reflog }
                    Button("Limpiar ramas…") { app.selected?.sheet = .cleanup }
                    Button("Identidad y firma…") { app.selected?.sheet = .identity }
                    Divider()
                    Button("Abrir en la terminal") { if let store = app.selected { ExternalApp.openInTerminal(store.id) } }
                        .keyboardShortcut("t", modifiers: [.command, .option])
                    Menu("Comandos propios") {
                        ForEach(commandData.isEmpty ? [] : CustomCommand.all) { command in Button(command.name) { run { await $0.run(command) } } }
                        SettingsLink { Text("Editar comandos…") }
                    }
                    Divider()
                    Button("Nueva rama…") { app.selected?.prompt = .branch(at: nil) }.keyboardShortcut("b")
                }
                .disabled(app.selected == nil)
            }
        }
        Settings { SettingsView().preferredColorScheme(appearance.scheme).tint(Theme.accent) }
    }

    private func run(_ action: @escaping (RepositoryStore) async -> Void) {
        guard let store = app.selected else { return }
        Task { await action(store) }
    }
}

/// Quitting in the middle of a rebase or a push would leave it half done.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppModel? {
        didSet {
            let folders = waiting
            waiting = []
            open(folders)
            if let pull = waitingPull {
                waitingPull = nil
                openPullRequest(pull.number, in: pull.folder)
            }
        }
    }
    /// Folders that arrived before the window.
    private var waiting: [URL] = []
    /// The alert that opened the app.
    private var waitingPull: (folder: URL, number: Int)?

    /// From the Dock, Finder or the `votkraken` command.
    func application(_ application: NSApplication, open urls: [URL]) { open(urls.filter(\.isFileURL)) }

    private func open(_ folders: [URL]) {
        guard let app else { waiting += folders; return }
        guard !folders.isEmpty else { return }
        Task { for folder in folders { await app.openFromOutside(folder) } }
    }

    private func openPullRequest(_ number: Int, in folder: URL) {
        guard let app else { waitingPull = (folder, number); return }
        Task { await app.openPullRequest(number, in: folder) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = AppLanguage.atLaunch
        UNUserNotificationCenter.current().delegate = self
        // Curly quotes and long dashes would break the code written in the app.
        for key in ["NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled", "NSAutomaticTextReplacementEnabled"] {
            UserDefaults.standard.set(false, forKey: key)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if AppLanguage.opensAgain { AppLanguage.openAfterQuitting() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let work = app?.workInProgress else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = tr("¿Salir ahora?")
        alert.informativeText = tr("Todavía está en marcha: \(work). Si sales, puede quedar a medias.")
        alert.addButton(withTitle: tr("Esperar"))
        alert.addButton(withTitle: tr("Salir")).hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Without this, macOS hides the alerts while the app is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let target = Notifier.target(of: response.notification.request.content.userInfo) else { return }
        await openPullRequest(target.number, in: target.folder)
    }
}
