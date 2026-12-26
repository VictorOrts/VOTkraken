import SwiftUI

/// A button that turns into the explanation of a commit or a branch.
struct ExplanationCard: View {
    let client: GitClient
    /// Nothing for a single commit.
    var base: String?
    let head: String
    @State private var explanation: ChangeExplainer.Explanation?
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        switch CommitWriter.availability {
        case .unsupported: EmptyView()
        case .notReady(let reason): Button("Explicar los cambios", systemImage: "sparkles") {}.controlSize(.small).disabled(true).help(reason)
        case .ready: content.onDisappear { task?.cancel() }
        }
    }

    @ViewBuilder private var content: some View {
        if let explanation {
            VStack(alignment: .leading, spacing: 8) {
                Label("Explicación", systemImage: "sparkles").font(.caption.bold()).foregroundStyle(Theme.accent)
                Text(verbatim: explanation.summary).fixedSize(horizontal: false, vertical: true)
                ForEach(explanation.points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: "•").foregroundStyle(Theme.accent).accessibilityHidden(true)
                        Text(verbatim: point).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(.secondary)
                }
                Text("Escrita por el modelo de Apple en este Mac. Puede equivocarse.").font(.caption2).foregroundStyle(.tertiary)
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.accent.opacity(0.08), in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.accent.opacity(0.3)) }
        } else {
            HStack(spacing: 8) {
                if task == nil {
                    Button("Explicar los cambios", systemImage: "sparkles", action: start)
                        .help("Resume los cambios en palabras sencillas, con el modelo de Apple. Nada sale del Mac.")
                } else {
                    ProgressView().controlSize(.mini)
                    Text("Leyendo los cambios…").foregroundStyle(.secondary)
                    Button("Cancelar") { task?.cancel(); task = nil }
                }
                if let error { Text(verbatim: error).font(.caption).foregroundStyle(Theme.warning) }
            }
            .controlSize(.small)
        }
    }

    private func start() {
        error = nil
        task = Task {
            do {
                let change = try await client.change(from: base, to: head)
                let found = try await ChangeExplainer.explain(patch: change.patch, messages: change.messages)
                guard !Task.isCancelled else { return }
                explanation = found
            } catch {
                if Task.isCancelled { return }
                self.error = tr("No se pudo explicar: \(error.localizedDescription)")
            }
            task = nil
        }
    }
}
