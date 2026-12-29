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
    @AppStorage("pullAutostash") private var pullAutostash = false
    @AppStorage(ExternalApp.editorKey) private var editor = ""
    @AppStorage(ExternalApp.terminalKey) private var terminal = "com.apple.Terminal"
    @AppStorage(ExternalApp.diffToolKey) private var diffTool = ExternalApp.ownDiffTool
    @State private var commands = CustomCommand.all
    @State private var version: String?

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                Form {
                    Section("Aspecto") {
                        Picker("Tema", selection: $appearance) {
                            ForEach(Appearance.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
                        }
                    }
                    Section("Idioma") {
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
                    }
                    Section("Diff") { Toggle("Mostrar lado a lado", isOn: $sideBySide) }
                    Section("Aplicaciones") {
                        Picker("Editor", selection: $editor) {
                            Text("La de cada tipo de archivo").tag("")
                            ForEach(ExternalApp.editors) { Text($0.name).tag($0.id) }
                        }
                        Picker("Terminal", selection: $terminal) { ForEach(ExternalApp.terminals) { Text($0.name).tag($0.id) } }
                        Picker("Comparar archivos con", selection: $diffTool) {
                            ForEach(ExternalApp.diffTools, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                }
            }
            Tab("Git", systemImage: "arrow.triangle.branch") {
                Form {
                    Section("Git") {
                        TextField("Ejecutable", text: $gitPath, prompt: Text(GitRunner.defaultExecutablePath))
                        LabeledContent("En uso", value: version ?? tr("No se pudo ejecutar git"))
                        if !gitPath.isEmpty, !FileManager.default.isExecutableFile(atPath: gitPath) {
                            Text("La ruta no es un ejecutable. Se usa \(GitRunner.defaultExecutablePath).")
                                .foregroundStyle(Theme.warning)
                        }
                    }
                    Section("Ramas") {
                        Picker("Al fusionar", selection: $mergeMode) {
                            ForEach(MergeMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .help("El menú de cada rama permite elegir otra forma para una fusión concreta")
                    }
                    GlobalFilesSection()
                    Section("Remotos") {
                        Picker("Pull por defecto", selection: $pullMode) {
                            ForEach(PullMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Toggle("Apartar los cambios sin commit al hacer pull", isOn: $pullAutostash)
                            .help("Los guarda en un stash y los recupera al terminar (--autostash)")
                        Toggle("Mover las ramas intermedias al hacer rebase", isOn: $updateRefs)
                            .help("Útil con ramas apiladas (--update-refs)")
                        Picker("Fetch automático", selection: $autoFetchMinutes) {
                            Text("Nunca").tag(0)
                            ForEach([1, 5, 15, 30], id: \.self) { Text("Cada \($0) min").tag($0) }
                        }
                    }
                }
            }
            Tab("Cuentas", systemImage: "person.crop.circle") { Form { ForgeSettings() } }
            Tab("Comandos", systemImage: "terminal") {
                Form {
                    Section {
                        ForEach(commands) { command in
                            let row = $commands.row(command)
                            HStack(alignment: .top) {
                                VStack {
                                    TextField("Nombre", text: row.name)
                                    TextField("Script", text: row.script, axis: .vertical).font(.body.monospaced()).lineLimit(1...6)
                                }
                                Button("Quitar", systemImage: "trash") { commands.removeAll { $0.id == command.id } }.labelStyle(.iconOnly)
                            }
                        }
                        Button("Añadir comando") { commands.append(CustomCommand(name: tr("Nuevo comando"))) }
                    } header: { Text("Comandos propios") } footer: {
                        Text("Se ejecutan con zsh en la carpeta del repositorio. Disponen de $BRANCH, $SHA y $REPO.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .onChange(of: commands) { CustomCommand.save(commands) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 560)
        .task(id: gitPath) {
            let output = try? await GitRunner.run(["--version"], in: FileManager.default.temporaryDirectory)
            version = output?.trimmedString
        }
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
            Text("Se aplican a todos tus repositorios. Si el archivo no existe, se crea vacío al abrirlo.")
                .font(.caption).foregroundStyle(.secondary)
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
        Section {
            ForEach(ForgeHost.known, id: \.host) { TokenRow(host: $0.host) }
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
        } header: { Text("Cuentas") } footer: {
            Text("GitHub: Pull requests, Issues y Contents (lectura y escritura) y Actions (lectura). GitLab: permiso «api». Bitbucket: correo:token, o el token del repositorio.")
                .font(.caption).foregroundStyle(.secondary)
        }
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
            if isDenied { Text("macOS no permite los avisos. Actívalos en Ajustes del Sistema > Notificaciones.").foregroundStyle(Theme.warning) }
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
