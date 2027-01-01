import SwiftUI
import UniformTypeIdentifiers

/// The changes of a version, ready to correct and paste in its release.
struct ReleaseNotesSheet: View {
    let store: RepositoryStore
    /// Nothing for what has been done since the last version.
    let tag: Tag?
    @Environment(\.dismiss) private var dismiss
    @State private var earlier: [String]?
    @State private var start: String?
    @State private var text = ""

    private var ref: String { tag?.fullRef ?? "HEAD" }
    private var version: String { tag?.name ?? tr("Próxima versión") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Notas de la versión").font(.title2.bold())
            if let earlier {
                Picker("Cambios desde", selection: $start) {
                    ForEach(earlier, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                    Text("El principio").tag(String?.none)
                }
                .fixedSize()
                TextEditor(text: $text).accessibilityLabel("Notas de la versión").font(.body.monospaced()).padding(8).listWell()
                Text("Salen de los títulos de los commits, sin los de merge. Puedes corregirlas antes de copiarlas.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("Guardar como…") { save() }.disabled(earlier == nil)
                Spacer()
                Button("Cerrar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Copiar") {
                    ExternalApp.copy(text)
                    dismiss()
                }
                .mainButton().disabled(earlier == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 500)
        .task {
            await attempt {
                let found = try await store.client.earlierTags(than: ref)
                start = found.first
                earlier = found
            }
        }
        .task(id: earlier == nil ? nil : [start]) {
            guard earlier != nil else { return }
            await attempt {
                let titles = try await store.client.titles(from: start, to: ref)
                if !Task.isCancelled { text = ReleaseNotes.markdown(version: version, titles: titles) }
            }
        }
    }

    private func attempt(_ work: () async throws -> Void) async {
        do { try await work() } catch is CancellationError {} catch {
            store.errorMessage = error.localizedDescription
            dismiss()
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(store.name)-\(version).md".replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            dismiss()
        } catch {
            store.errorMessage = error.localizedDescription
            dismiss()
        }
    }
}
