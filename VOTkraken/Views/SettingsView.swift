import SwiftUI

struct SettingsView: View {
    @AppStorage(GitRunner.executablePathKey) private var gitPath = ""
    @AppStorage(PullMode.defaultsKey) private var pullMode = PullMode.merge
    @AppStorage(MergeMode.defaultsKey) private var mergeMode = MergeMode.configured
    @AppStorage("autoFetchMinutes") private var autoFetchMinutes = 0
    @AppStorage(Appearance.defaultsKey) private var appearance = Appearance.dark
    @AppStorage(AppLanguage.defaultsKey) private var language = AppLanguage.system
    @AppStorage("diff.sideBySide") private var sideBySide = false
    @AppStorage(GitClient.updateRefsKey) private var updateRefs = false
    @AppStorage(GitRunner.remembersResolutionsKey) private var remembersResolutions = false
    @AppStorage("pullAutostash") private var pullAutostash = false
    @AppStorage(ExternalApp.editorKey) private var editor = ""
    @AppStorage(ExternalApp.terminalKey) private var terminal = "com.apple.Terminal"
    @AppStorage(ExternalApp.diffToolKey) private var diffTool = ExternalApp.ownDiffTool
    @State private var version: String?

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { page { general } }
            Tab("Git", systemImage: "arrow.triangle.branch") { page { git } }
            Tab("Cuentas", systemImage: "person.crop.circle") { page { ForgeSettings() } }
            Tab("Comandos", systemImage: "terminal") { page { CommandSettings() } }
        }
        .frame(width: 580, height: 620)
        .task(id: gitPath) {
            let output = try? await GitRunner.run(["--version"], in: FileManager.default.temporaryDirectory)
            // Any program could be chosen, and many answer to this.
            version = output.map(\.trimmedString).flatMap { $0.hasPrefix("git version") ? $0 : nil }
        }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        Form { Group(content: content).listRowBackground(Theme.panel) }
            .formStyle(.grouped).scrollContentBackground(.hidden).background(Theme.background)
    }

    @ViewBuilder
    private var general: some View {
        Section("Aspecto") {
            Picker("Tema", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
            }
            Picker("Idioma", selection: $language) {
                ForEach(AppLanguage.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            .accessibilityIdentifier("language")
            .onChange(of: language) { language.apply() }
            if language != AppLanguage.atLaunch {
                LabeledContent("El idioma cambia al volver a abrir la app.") {
                    Button("Reiniciar ahora") { AppLanguage.restart() }
                }
            }
            Toggle(isOn: $sideBySide) {
                Text("Mostrar lado a lado")
                Text("Los cambios de un archivo, en dos columnas en vez de una.")
            }
        }
        Section {
            Picker("Editor", selection: $editor) {
                Text("La de cada tipo de archivo").tag("")
                ForEach(ExternalApp.editors) { Text($0.name).tag($0.id) }
            }
            Picker("Terminal", selection: $terminal) { ForEach(ExternalApp.terminals) { Text($0.name).tag($0.id) } }
            Picker("Comparar archivos con", selection: $diffTool) {
                ForEach(ExternalApp.diffTools(chosen: diffTool), id: \.id) { Text(verbatim: $0.name).tag($0.id) }
            }
        } header: { Text("Aplicaciones") } footer: {
            note("Solo salen las que hay en este Mac. Kaleidoscope, Beyond Compare y P4Merge necesitan además su comando de terminal.")
        }
    }

    @ViewBuilder
    private var git: some View {
        Section("Remotos") {
            Picker("Fetch automático", selection: $autoFetchMinutes) {
                Text("Nunca").tag(0)
                ForEach([1, 5, 15, 30], id: \.self) { Text("Cada \($0) min").tag($0) }
            }
            Picker("Pull por defecto", selection: $pullMode) {
                ForEach(PullMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(isOn: $pullAutostash) {
                Text("Apartar los cambios sin commit al hacer pull")
                Text("Los guarda en un stash y los recupera al terminar (--autostash).")
            }
        }
        Section("Ramas") {
            Picker(selection: $mergeMode) {
                ForEach(MergeMode.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Al fusionar")
                Text("El menú de cada rama permite elegir otra forma.")
            }
            Toggle(isOn: $updateRefs) {
                Text("Mover las ramas intermedias al hacer rebase")
                Text("Útil con ramas apiladas (--update-refs).")
            }
            Toggle(isOn: $remembersResolutions) {
                Text("Recordar cómo resuelves los conflictos")
                Text("Si el mismo conflicto vuelve a salir, por ejemplo al repetir un rebase, git escribe la misma solución y tú la revisas antes de prepararla (rerere).")
            }
        }
        GlobalFilesSection()
        Section("Programa") {
            LabeledContent {
                Button("Elegir…", action: chooseGit)
                if !gitPath.isEmpty { Button("Usar el automático") { gitPath = "" } }
            } label: {
                Text("Ejecutable de git")
                Text(verbatim: gitPath.isEmpty ? GitRunner.defaultExecutablePath : gitPath).textSelection(.enabled)
            }
            LabeledContent("En uso", value: version ?? tr("No se pudo ejecutar git"))
            if !gitPath.isEmpty, !FileManager.default.isExecutableFile(atPath: gitPath) {
                Text("La ruta no es un ejecutable. Se usa \(GitRunner.defaultExecutablePath).")
                    .foregroundStyle(Theme.warning)
            }
        }
    }

    private func chooseGit() {
        let panel = NSOpenPanel()
        panel.prompt = tr("Elegir")
        panel.directoryURL = GitRunner.executable.deletingLastPathComponent()
        panel.showsHiddenFiles = true
        // Homebrew's git is a link that survives updates; the file behind it does not.
        panel.resolvesAliases = false
        if panel.runModal() == .OK, let url = panel.url { gitPath = url.path }
    }
}

private func note(_ text: LocalizedStringKey) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }

/// Scripts of the user's own.
private struct CommandSettings: View {
    @State private var commands = CustomCommand.all
    /// The last one removed, and its place, while it can be put back.
    @State private var removed: (command: CustomCommand, index: Int)?

    var body: some View {
        Section {
            if commands.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Todavía no hay ninguno")
                    Text("Sirven para lanzar un script tuyo sin salir de la app: publicar, pasar los tests, limpiar…").font(.callout).foregroundStyle(.secondary)
                }
            }
            ForEach(commands) { command in
                let row = $commands.row(command)
                HStack(alignment: .top) {
                    VStack {
                        TextField("Nombre", text: row.name)
                        TextField("Script", text: row.script, axis: .vertical).font(.body.monospaced()).lineLimit(1...6)
                    }
                    Button("Quitar", systemImage: "trash") { remove(command) }.labelStyle(.iconOnly)
                }
            }
            if let removed {
                LabeledContent("Has quitado «\(removed.command.name)»") {
                    Button("Deshacer") {
                        commands.insert(removed.command, at: min(removed.index, commands.count))
                        self.removed = nil
                    }
                    .accessibilityIdentifier("restoreCommand")
                }
            }
            HStack {
                Button("Añadir comando") { commands.append(CustomCommand(name: tr("Nuevo comando"))) }
                if commands.isEmpty {
                    Button("Añadir un ejemplo") { commands.append(CustomCommand(name: tr("Últimos commits"), script: "git log --oneline -10 \"$SHA\"")) }
                }
            }
        } header: { Text("Comandos propios") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                note("Aparecen en el menú Repositorio > Comandos propios y en la paleta (⌘K).")
                note("Se ejecutan con zsh en la carpeta del repositorio. Disponen de $BRANCH, $SHA y $REPO.")
            }
        }
        .onChange(of: commands) { CustomCommand.save(commands) }
    }

    private func remove(_ command: CustomCommand) {
        guard let index = commands.firstIndex(where: { $0.id == command.id }) else { return }
        let old = commands.remove(at: index)
        // Without a script there is nothing to miss.
        removed = old.script.isEmpty ? nil : (old, index)
    }
}

/// Quick access to the user's global git configuration and ignore list.
private struct GlobalFilesSection: View {
    @State private var files = GlobalGitFiles(excludesFile: nil)
    @State private var error: String?

    var body: some View {
        Section {
            row("Configuración global", files.config)
            row("Gitignore global", files.ignore)
            if let error { Text(verbatim: error).foregroundStyle(Theme.warning) }
        } header: { Text("Archivos globales de git") } footer: {
            note("Se aplican a todos tus repositorios. Si el archivo no existe, se crea vacío al abrirlo.")
        }
        .task { files = await GlobalGitFiles.load() }
    }

    private func row(_ title: LocalizedStringKey, _ url: URL) -> some View {
        LabeledContent {
            Button("Abrir") { open(url) { ExternalApp.openText(url) } }
            Button("Mostrar en Finder", systemImage: "folder") {
                open(url) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            .labelStyle(.iconOnly)
            .help("Mostrar en Finder")
        } label: {
            Text(title)
            Text(verbatim: (url.path as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
        }
    }

    private func open(_ url: URL, _ action: () -> Void) {
        do {
            try GlobalGitFiles.createIfMissing(url)
            error = nil
            action()
        } catch { self.error = error.localizedDescription }
    }
}

/// Tokens, one per server, and the servers of one's own.
private struct ForgeSettings: View {
    @State private var hosts = ForgeHost.custom
    @AppStorage(Notifier.minutesKey) private var minutes = 0
    @State private var isDenied = false

    var body: some View {
        ForEach(ForgeHost.known, id: \.host) { server in
            Section { TokenRow(host: server.host) } header: { Text(verbatim: server.kind.rawValue) } footer: { permissions(server.kind) }
        }
        Section {
            ForEach(hosts) { host in
                let row = $hosts.row(host)
                HStack {
                    TextField("Servidor", text: row.host, prompt: Text(verbatim: "git.example.com"))
                    Picker("Tipo", selection: row.kind) {
                        ForEach([ForgeKind.gitHub, .gitLab], id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Button("Quitar", systemImage: "trash") {
                        // Another row may be about the same server, or it may be one of the known ones.
                        let name = host.host.lowercased()
                        if !ForgeHost.known.contains(where: { $0.host == name }), hosts.count(where: { $0.host.lowercased() == name }) == 1 {
                            TokenStore.save("", for: name)
                        }
                        hosts.removeAll { $0.id == host.id }
                    }
                    .labelStyle(.iconOnly)
                }
                if host.host.contains(".") { TokenRow(host: host.host.lowercased()).id(host.host) }
            }
            Button("Añadir servidor propio") { hosts.append(ForgeHost(host: "", kind: .gitHub)) }
        } header: { Text("Servidores propios") } footer: { note("Un GitHub Enterprise o un GitLab de tu empresa.") }
        .onChange(of: hosts) {
            // People paste the whole address.
            for index in hosts.indices where hosts[index].host.contains("/") { hosts[index].host = ForgeHost.name(in: hosts[index].host) }
            ForgeHost.save(hosts.filter { $0.host.contains(".") })
        }
        Section("Avisos") {
            Picker("Revisiones pedidas y checks terminados", selection: $minutes) {
                Text("Nunca").tag(0)
                ForEach([5, 15, 30], id: \.self) { Text("Cada \($0) min").tag($0) }
            }
            .onChange(of: minutes) { if minutes > 0 { Task { isDenied = await !Notifier.requestPermission() } } }
            if isDenied, minutes > 0 {
                LabeledContent {
                    Button("Abrir Ajustes del Sistema") { NSWorkspace.shared.open(Self.systemSettings) }
                } label: { Text("macOS no permite los avisos. Actívalos en Ajustes del Sistema > Notificaciones.").foregroundStyle(Theme.warning) }
            }
        }
        .task { isDenied = await Notifier.isDenied() }
        // Back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { isDenied = await Notifier.isDenied() }
        }
    }

    private static let systemSettings = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!

    private func permissions(_ kind: ForgeKind) -> some View {
        switch kind {
        case .gitHub: note("Si usas un token: Pull requests, Issues y Contents (lectura y escritura) y Actions (lectura).")
        case .gitLab: note("Si usas un token: permiso «api».")
        case .bitbucket: note("Escribe correo:token, o el token del repositorio. Git también lo usa para push y pull por HTTPS si no tiene otra credencial.")
        }
    }
}

private struct TokenRow: View {
    let host: String
    @State private var token = ""
    /// Unknown until the keychain has been read.
    @State private var hasToken: Bool?
    @State private var status: Status?
    @State private var typesToken = false

    /// Where the app can sign in from the browser.
    private var service: ForgeLogin.Service? { .at(host) }
    private var canSignIn: Bool { service != nil }
    private var hasFailed: Bool { if case .failed = status { true } else { false } }

    private enum Status { case checking, connected(String), failed(String) }

    /// Asks the server whose token it is, so a wrong one shows here and not later.
    private func check() async {
        guard let stored = TokenStore.read(host), let server = ForgeRepository.server(host) else { status = nil; return }
        status = .checking
        do {
            // A session may have expired since it was last used.
            let token = try await ForgeAccount.at(host)?.token() ?? stored
            status = .connected(try await server.client(token: token).currentUser())
        } catch let error as ForgeError where error.status == 403 {
            status = nil // Valid, but without permission to say whose it is.
        } catch is CancellationError {
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !canSignIn {
                field
            } else if hasToken == true {
                LabeledContent { Button("Cerrar sesión", action: remove) } label: { Text(verbatim: host) }
            }
            switch status {
            case nil: EmptyView()
            case .checking: Text("Comprobando el token…").foregroundStyle(.secondary)
            case .connected(let user): Label("Conectado como \(user)", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.added)
            case .failed(let reason): Label { Text(verbatim: reason) } icon: { Image(systemName: "exclamationmark.triangle.fill") }.foregroundStyle(Theme.removed)
            }
            // Signed in, the buttons to do it again would only confuse; an expired session needs them.
            if let service, hasToken == false || hasFailed {
                ForgeLoginRow(service: service) { Task { await load() } }
                if typesToken { field } else { Button("Usar un token") { typesToken = true }.buttonStyle(.link) }
            }
        }
        .font(.callout)
        .task { await load() }
    }

    private func load() async {
        hasToken = TokenStore.read(host) != nil
        await check()
    }

    private func remove() {
        TokenStore.save("", for: host)
        (hasToken, status) = (false, nil)
        typesToken = false
    }

    private var field: some View {
        HStack {
            SecureField(text: $token, prompt: Text(hasToken == true ? "Guardado en el llavero" : "Token")) { Text(verbatim: host) }
                .accessibilityLabel(Text(verbatim: host))
            Button("Guardar") {
                hasToken = TokenStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: host)
                token = ""
                typesToken = false
                Task { await check() }
            }
            .disabled(token.isEmpty)
            if hasToken == true, !canSignIn { Button("Borrar", action: remove) }
        }
    }
}
