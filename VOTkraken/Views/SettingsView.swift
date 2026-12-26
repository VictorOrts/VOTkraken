import SwiftUI

struct SettingsView: View {
    @AppStorage(GitRunner.executablePathKey) private var gitPath = ""
    @AppStorage(PullMode.defaultsKey) private var pullMode = PullMode.merge
    @AppStorage("autoFetchMinutes") private var autoFetchMinutes = 0
    @AppStorage(Appearance.defaultsKey) private var appearance = Appearance.dark
    @AppStorage("diff.sideBySide") private var sideBySide = false
    @AppStorage(GitClient.updateRefsKey) private var updateRefs = false
    @AppStorage("pullAutostash") private var pullAutostash = false
    @AppStorage(ExternalApp.editorKey) private var editor = ""
    @AppStorage(ExternalApp.terminalKey) private var terminal = "com.apple.Terminal"
    @AppStorage(ExternalApp.diffToolKey) private var diffTool = "opendiff"
    @State private var commands = CustomCommand.all
    @State private var version: String?

    var body: some View {
        Form {
            Section("Aspecto") {
                Picker("Tema", selection: $appearance) {
                    ForEach(Appearance.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
                }
            }
            Section("Git") {
                TextField("Ejecutable", text: $gitPath, prompt: Text(GitRunner.defaultExecutablePath))
                LabeledContent("En uso", value: version ?? tr("No se pudo ejecutar git"))
                if !gitPath.isEmpty, !FileManager.default.isExecutableFile(atPath: gitPath) {
                    Text("La ruta no es un ejecutable. Se usa \(GitRunner.defaultExecutablePath).")
                        .foregroundStyle(Theme.warning)
                }
            }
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
            Section {
                ForEach($commands) { $command in
                    HStack(alignment: .top) {
                        VStack {
                            TextField("Nombre", text: $command.name)
                            TextField("Script", text: $command.script, axis: .vertical).font(.body.monospaced()).lineLimit(1...6)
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
            ForgeSettings()
            Section("Diff") { Toggle("Mostrar lado a lado", isOn: $sideBySide) }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 720)
        .task(id: gitPath) {
            let output = try? await GitRunner.run(["--version"], in: FileManager.default.temporaryDirectory)
            version = output?.trimmedString
        }
    }
}

/// Tokens, one per server, and the servers of one's own.
private struct ForgeSettings: View {
    @State private var hosts = ForgeHost.custom
    @AppStorage(Notifier.minutesKey) private var minutes = 0
    @State private var isDenied = false

    var body: some View {
        Section {
            ForEach(ForgeHost.known, id: \.host) { TokenRow(host: $0.host, kind: $0.kind) }
            ForEach($hosts) { $host in
                HStack {
                    TextField("Servidor", text: $host.host, prompt: Text(verbatim: "git.example.com"))
                    Picker("Tipo", selection: $host.kind) {
                        ForEach([ForgeKind.gitHub, .gitLab], id: \.self) { Text(verbatim: $0.rawValue).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Button("Quitar", systemImage: "trash") {
                        TokenStore.save("", for: host.host.lowercased())
                        hosts.removeAll { $0.id == host.id }
                    }
                    .labelStyle(.iconOnly)
                }
                if host.host.contains(".") { TokenRow(host: host.host.lowercased(), kind: host.kind).id(host.host) }
            }
            Button("Añadir servidor propio") { hosts.append(ForgeHost(host: "", kind: .gitHub)) }
        } header: { Text("Cuentas") } footer: {
            Text("GitHub: Pull requests, Issues y Contents (lectura y escritura), Checks y Actions (lectura). GitLab: permiso «api». Bitbucket: correo:token, o el token del repositorio.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: hosts) { ForgeHost.save(hosts.filter { $0.host.contains(".") }) }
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
    let kind: ForgeKind
    @State private var token = ""
    @State private var hasToken = false

    var body: some View {
        HStack {
            SecureField(text: $token, prompt: Text(hasToken ? "Guardado en el llavero" : "Token")) { Text(verbatim: host) }
            Button("Guardar") {
                hasToken = TokenStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines), for: host)
                token = ""
            }
            .disabled(token.isEmpty)
            if hasToken { Button("Borrar") { TokenStore.save("", for: host); hasToken = false } }
        }
        .onAppear { hasToken = TokenStore.read(host) != nil }
    }
}
