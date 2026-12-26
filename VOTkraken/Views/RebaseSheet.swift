import SwiftUI

struct RebaseSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var steps: [RebaseStep]
    @AppStorage(GitClient.updateRefsKey) private var updateRefs = false
    private let original: [RebaseStep]

    init(store: RepositoryStore, steps: [RebaseStep]) {
        self.store = store
        original = steps
        _steps = State(initialValue: steps)
    }

    /// git cannot squash into nothing: the first commit kept must be a pick or a reword.
    private var problem: String? {
        guard let first = steps.first(where: { $0.action != .drop }) else { return tr("Conserva al menos un commit.") }
        if first.action == .squash || first.action == .fixup { return tr("El primer commit no tiene otro anterior con el que unirse.") }
        if steps.contains(where: { $0.action == .reword && $0.message.allSatisfy(\.isWhitespace) }) {
            return tr("Escribe un mensaje para cada commit con reword.")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rebase interactivo").font(.title2.bold())
            Text("Se aplican de arriba abajo, del más antiguo al más reciente. Arrastra para reordenar.")
                .foregroundStyle(.secondary)
            List {
                ForEach($steps) { $step in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Picker("Acción", selection: $step.action) {
                                ForEach(RebaseStep.Action.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 220)
                            Text(step.commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                            Text(step.commit.subject).lineLimit(1)
                                .strikethrough(step.action == .drop)
                                .foregroundStyle(step.action == .drop ? .secondary : .primary)
                            Spacer()
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        }
                        if step.action == .reword {
                            TextField("Mensaje", text: $step.message, axis: .vertical).accessibilityLabel("Mensaje").lineLimit(1...6)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    .padding(.vertical, 3)
                }
                .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
            }
            .listWell()
            Toggle("Mover también las ramas intermedias (--update-refs)", isOn: $updateRefs)
            HStack {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                } else {
                    Text("Reescribe la historia de «\(store.status.branch ?? "HEAD")».").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Iniciar rebase") {
                    dismiss()
                    Task { await store.rebaseInteractively(steps, originalFirst: original[0].commit) }
                }
                .keyboardShortcut(.defaultAction).tint(Theme.button)
                .disabled(problem != nil || steps == original)
            }
        }
        .padding(20)
        .frame(width: 740, height: 480)
    }
}
