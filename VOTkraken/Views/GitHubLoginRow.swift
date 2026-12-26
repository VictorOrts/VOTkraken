import SwiftUI

/// Signs in to GitHub from the browser, without creating a token by hand.
struct GitHubLoginRow: View {
    let onSignIn: () -> Void
    @State private var code: GitHubLogin.DeviceCode?
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Group {
            if let code {
                LabeledContent {
                    Button("Copiar y abrir GitHub") {
                        ExternalApp.copy(code.userCode)
                        NSWorkspace.shared.open(code.verificationUri)
                    }
                    Button("Cancelar", action: cancel)
                } label: {
                    Text(verbatim: code.userCode).font(.title2.monospaced().bold()).textSelection(.enabled)
                    Text("Escribe este código en GitHub. Esperando tu permiso…")
                }
            } else {
                LabeledContent {
                    Button("Iniciar sesión con GitHub", action: start).disabled(task != nil)
                } label: { Text(verbatim: "github.com") }
            }
            if let error { Text(verbatim: error).foregroundStyle(Theme.warning) }
        }
        .onDisappear(perform: cancel)
    }

    private func start() {
        error = nil
        task = Task {
            do {
                let login = GitHubLogin(), code = try await login.start()
                try Task.checkCancellation()
                self.code = code
                let credential = try await login.wait(for: code)
                try Task.checkCancellation()
                if TokenStore.save(credential, for: "github.com") { onSignIn() } else { error = tr("No se pudo guardar en el llavero.") }
            } catch {
                // `cancel` already cleaned up, and another attempt may be running.
                if Task.isCancelled { return }
                self.error = error.localizedDescription
            }
            if Task.isCancelled { return }
            (task, code) = (nil, nil)
        }
    }

    private func cancel() {
        task?.cancel()
        (task, code) = (nil, nil)
    }
}
