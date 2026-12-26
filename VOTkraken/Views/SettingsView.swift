import SwiftUI

struct SettingsView: View {
    @AppStorage(GitRunner.executablePathKey) private var gitPath = ""
    @AppStorage(PullMode.defaultsKey) private var pullMode = PullMode.merge
    @AppStorage("autoFetchMinutes") private var autoFetchMinutes = 0
    @AppStorage("diff.sideBySide") private var sideBySide = false
    @State private var version: String?
    @State private var token = ""
    @State private var hasToken = false

    var body: some View {
        Form {
            Section("Git") {
                TextField("Ejecutable", text: $gitPath, prompt: Text(GitRunner.defaultExecutablePath))
                LabeledContent("En uso", value: version ?? "No se pudo ejecutar git")
                if !gitPath.isEmpty, !FileManager.default.isExecutableFile(atPath: gitPath) {
                    Text("La ruta no es un ejecutable. Se usa \(GitRunner.defaultExecutablePath).")
                        .foregroundStyle(Theme.warning)
                }
            }
            Section("Remotos") {
                Picker("Pull por defecto", selection: $pullMode) {
                    ForEach(PullMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Fetch automático", selection: $autoFetchMinutes) {
                    Text("Nunca").tag(0)
                    ForEach([1, 5, 15, 30], id: \.self) { Text("Cada \($0) min").tag($0) }
                }
            }
            Section("GitHub") {
                HStack {
                    SecureField("Token", text: $token, prompt: Text(hasToken ? "Guardado en el llavero" : "github_pat_…"))
                    Button("Guardar") {
                        hasToken = TokenStore.save(token.trimmingCharacters(in: .whitespacesAndNewlines))
                        token = ""
                    }
                    .disabled(token.isEmpty)
                    if hasToken { Button("Borrar") { TokenStore.save(""); hasToken = false } }
                }
                Text("Opcional en repositorios públicos. Permisos: Pull requests (lectura y escritura) y Checks (lectura).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { hasToken = TokenStore.read() != nil }
            Section("Diff") { Toggle("Mostrar lado a lado", isOn: $sideBySide) }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .task(id: gitPath) {
            let output = try? await GitRunner.run(["--version"], in: FileManager.default.temporaryDirectory)
            version = output?.trimmedString
        }
    }
}
