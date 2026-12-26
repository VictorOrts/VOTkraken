import SwiftUI

/// Signs in to GitHub or GitLab from the browser, without creating a token by hand.
struct ForgeLoginRow: View {
    let service: ForgeLogin.Service
    let onSignIn: () -> Void
    @State private var code: ForgeLogin.DeviceCode?
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Group {
            if let code {
                LabeledContent {
                    Button("Copiar y abrir \(service.kind.rawValue)") {
                        ExternalApp.copy(code.userCode)
                        NSWorkspace.shared.open(code.verificationUri)
                    }
                    Button("Cancelar", action: cancel)
                } label: {
                    Text(verbatim: code.userCode).font(.title2.monospaced().bold()).textSelection(.enabled)
                    Text("Escribe este código en \(service.kind.rawValue). Esperando tu permiso…")
                }
            } else {
                LabeledContent {
                    Button("Iniciar sesión con \(service.kind.rawValue)", action: start).disabled(task != nil)
                } label: { Text(verbatim: service.host) }
            }
            if let error { Text(verbatim: error).foregroundStyle(Theme.warning) }
        }
        .onDisappear(perform: cancel)
    }

    private func start() {
        error = nil
        task = Task {
            do {
                let login = ForgeLogin(service: service), code = try await login.start()
                try Task.checkCancellation()
                self.code = code
                let credential = try await login.wait(for: code)
                try Task.checkCancellation()
                if TokenStore.save(credential, for: service.host) { onSignIn() } else { error = tr("No se pudo guardar en el llavero.") }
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
