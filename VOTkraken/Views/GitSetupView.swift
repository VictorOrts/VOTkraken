import SwiftUI

/// Shown instead of the app while there is no git to work with.
struct GitSetupView: View {
    @Environment(AppModel.self) private var app
    @State private var homebrew = GitSetup.homebrew()
    @State private var installation: Task<Void, Never>?
    @State private var progress = ""
    @State private var failure: String?
    @State private var isWaiting = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "shippingbox").font(.system(size: 46, weight: .light)).foregroundStyle(Theme.accent)
            VStack(spacing: 6) {
                Text("Falta git").font(.title.bold())
                Text("VOTkraken usa el git de tu Mac y no lo ha encontrado.").foregroundStyle(.secondary)
            }
            if installation != nil {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Instalando git con Homebrew…").bold()
                    Text(verbatim: progress).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Button("Cancelar") { installation?.cancel() }
                }
                .frame(width: 460)
            } else {
                options
            }
            if let failure {
                ScrollView {
                    Text(verbatim: failure).font(.caption.monospaced()).foregroundStyle(Theme.removed)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(width: 460).frame(maxHeight: 140)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The other installers finish outside the app.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                homebrew = GitSetup.homebrew()
                if installation == nil { await app.checkGit() }
            }
        }
    }

    private var options: some View {
        VStack(spacing: 12) {
            if let homebrew {
                Button("Instalar con Homebrew") { install(with: homebrew) }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Button("Instalar Homebrew y git") { attempt { try GitSetup.installHomebrewInTerminal() } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Text("Se abre la Terminal con el instalador oficial de Homebrew. Te pedirá la contraseña del Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Usar las herramientas de Apple") { attempt { try await GitSetup.installAppleTools() } }.controlSize(.large)
            Text(isWaiting ? "Esperando a que termine la instalación. La app seguirá sola." : "Si ya tienes git en otro sitio, elige dónde está en Ajustes > Git.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center).frame(width: 460)
    }

    private func attempt(_ action: @escaping @MainActor () async throws -> Void) {
        failure = nil
        Task {
            do {
                try await action()
                isWaiting = true
            } catch { failure = error.localizedDescription }
        }
    }

    private func install(with homebrew: URL) {
        failure = nil
        progress = ""
        installation = Task {
            do {
                try await GitSetup.install(with: homebrew) { line in Task { @MainActor in progress = line } }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
            installation = nil
            await app.checkGit()
        }
    }
}
