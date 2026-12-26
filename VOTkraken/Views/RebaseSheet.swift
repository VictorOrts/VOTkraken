import SwiftUI

/// The commit workshop: on one side what to do with each commit, on the other how the branch will end up.
struct RebaseSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var steps: [RebaseStep]
    @State private var splitting: RebaseStep?
    @State private var forecast: RebaseForecast?
    @State private var isForecasting = true
    @State private var isPublished = false
    @AppStorage(GitClient.updateRefsKey) private var updateRefs = false
    private let original: [RebaseStep]

    init(store: RepositoryStore, steps: [RebaseStep], splitting: String?) {
        self.store = store
        original = steps
        _steps = State(initialValue: steps)
        _splitting = State(initialValue: steps.first { $0.commit.hash == splitting })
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
        Group {
            if let step = splitting {
                SplitCommitView(store: store, step: step) { halves in
                    if let halves, let index = steps.firstIndex(where: { $0.id == step.id }) { steps.replaceSubrange(index...index, with: halves) }
                    splitting = nil
                }
            } else {
                workshop
            }
        }
        .padding(20)
        .frame(width: 1000, height: 620)
    }

    private var workshop: some View {
        let results = RebaseResult.of(steps, original: original)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Taller de commits").font(.title2.bold())
            Text("Se aplican de arriba abajo, del más antiguo al más reciente. Arrastra para reordenar.")
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Qué hacer con cada commit").font(.caption.bold()).foregroundStyle(.secondary)
                    List {
                        ForEach($steps) { $step in row($step) }
                            .onMove { steps.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listWell()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Así quedará")
                        Spacer()
                        Text(verbatim: "\(original.count) → \(results.count)").monospacedDigit()
                    }
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) { ForEach(results) { result($0, isLast: $0.id == results.last?.id) } }.padding(10)
                    }
                    .frame(maxWidth: .infinity).listWell()
                    .accessibilityElement(children: .contain).accessibilityIdentifier("resultado del rebase")
                }
                .frame(width: 330)
            }
            outcome
            Toggle("Mover también las ramas intermedias (--update-refs)", isOn: $updateRefs)
            HStack {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                } else {
                    // Undoing only takes the current branch back.
                    Text(updateRefs ? tr("Reescribe la historia de «\(store.status.branch ?? "HEAD")».") : tr("Reescribe la historia de «\(store.status.branch ?? "HEAD")». Se puede deshacer."))
                        .foregroundStyle(.secondary)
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
        .task(id: steps) { await look() }
    }

    /// Tries it apart, so conflicts are known before starting.
    private func look() async {
        isForecasting = true
        do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        let found = problem == nil ? try? await store.client.forecast(steps, originalFirst: original[0].commit) : nil
        let first = RebaseResult.untouchedCount(steps, original: original)
        let published = original.indices.contains(first) ? (try? await store.client.isPublished(original[first].commit.hash)) ?? false : false
        guard !Task.isCancelled else { return }
        (forecast, isPublished, isForecasting) = (found, published, false)
    }

    private var outcome: some View {
        VStack(alignment: .leading, spacing: 4) {
            if steps == original {
                Label("Elige una acción, reordena o parte un commit.", systemImage: "hand.tap").foregroundStyle(.secondary)
            } else if isForecasting {
                Label("Comprobando si hay conflictos…", systemImage: "hourglass").foregroundStyle(.secondary)
            } else {
                switch forecast {
                case .conflict(let conflict):
                    Label("Habrá un conflicto al aplicar «\(conflict.commit.subject)» en \(conflict.files.joined(separator: ", ")). Podrás resolverlo o abortar.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                case .clean(keepsFiles: true):
                    Label("Sin conflictos. Los archivos quedan exactamente como están ahora.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.added)
                case .clean(keepsFiles: false):
                    Label("Sin conflictos, pero los archivos no quedarán como están ahora.", systemImage: "checkmark.circle").foregroundStyle(Theme.warning)
                case nil:
                    Label("No se puede saber de antemano si habrá conflictos.", systemImage: "questionmark.circle").foregroundStyle(.secondary)
                }
                if isPublished {
                    Label("Estos commits ya están en el remoto: después tendrás que forzar el push.", systemImage: "icloud.and.arrow.up").foregroundStyle(Theme.warning)
                }
            }
        }
        .font(.callout).lineLimit(2).frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
    }

    private func color(_ step: RebaseStep) -> Color {
        Theme.lane(original.firstIndex { $0.commit.hash == step.origin } ?? 0)
    }

    private func row(_ step: Binding<RebaseStep>) -> some View {
        let value = step.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Circle().fill(color(value)).frame(width: 9, height: 9)
                Picker("Acción", selection: step.action) {
                    ForEach(RebaseStep.Action.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 210)
                Text(value.commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                Text(value.commit.subject).lineLimit(1)
                    .strikethrough(value.action == .drop)
                    .foregroundStyle(value.action == .drop ? .secondary : .primary)
                Spacer()
                Button("Partir en dos", systemImage: "scissors") { splitting = value }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.accent).disabled(value.action == .drop).help("Partir en dos commits")
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            }
            if value.action == .reword {
                TextField("Mensaje", text: step.message, axis: .vertical).accessibilityLabel("Mensaje").lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .padding(.vertical, 3)
    }

    private func result(_ result: RebaseResult, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                HStack(spacing: -5) { ForEach(result.parts.prefix(4)) { Circle().fill(color($0)).stroke(Theme.background, lineWidth: 1.5).frame(width: 13, height: 13) } }.frame(width: 34)
                if !isLast { Theme.neutral.opacity(0.5).frame(width: 2).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: result.title).lineLimit(2)
                Text(result.isUntouched ? tr("No cambia") : result.parts.count > 1 ? tr("\(result.parts.count) commits en uno") : tr("Se vuelve a escribir"))
                    .font(.caption).foregroundStyle(result.isUntouched ? .secondary : Theme.accent)
            }
            .padding(.bottom, 12)
            Spacer(minLength: 0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Shares out the changes of a commit between two.
private struct SplitCommitView: View {
    let store: RepositoryStore
    let step: RebaseStep
    /// With `nil` when the user goes back.
    let finish: ([RebaseStep]?) -> Void
    @State private var files: [SplitFile]?
    @State private var first: [String: Set<Int>] = [:]
    @State private var firstMessage = ""
    @State private var secondMessage: String
    @State private var isWorking = false
    @State private var failure: String?

    init(store: RepositoryStore, step: RebaseStep, finish: @escaping ([RebaseStep]?) -> Void) {
        (self.store, self.step, self.finish) = (store, step, finish)
        _secondMessage = State(initialValue: step.message)
    }

    private static let colors = (first: Theme.accent, second: Theme.orange)
    private var total: Int { (files ?? []).reduce(0) { $0 + $1.pieces } }
    private var chosen: Int { first.values.reduce(0) { $0 + $1.count } }
    private var isReady: Bool {
        chosen > 0 && chosen < total && !isWorking && ![firstMessage, secondMessage].contains { $0.allSatisfy(\.isWhitespace) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Partir «\(step.commit.subject)»").font(.title2.bold()).lineLimit(1)
            Text("Pulsa cada cambio para pasarlo al primer commit o devolverlo al segundo. Entre los dos suman lo mismo que ahora.").foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 14) {
                message(tr("Primero"), chosen, $firstMessage, Self.colors.first)
                message(tr("Segundo"), total - chosen, $secondMessage, Self.colors.second)
            }
            if let files {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) { ForEach(files) { file($0) } }.padding(10)
                }
                .frame(maxWidth: .infinity).listWell()
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning).lineLimit(2)
                } else if files != nil, total < 2 {
                    Label("Solo tiene un cambio, así que no se puede partir.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                } else {
                    Text("No cambia nada hasta que inicies el rebase.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Volver", role: .cancel) { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Partir") { Task { await split() } }.keyboardShortcut(.defaultAction).tint(Theme.button).disabled(!isReady)
            }
        }
        .task {
            do { files = try await store.client.splitFiles(of: step.commit) } catch {
                failure = error.localizedDescription
                files = []
            }
        }
    }

    private func split() async {
        guard let files else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            finish(try await store.client.split(step, files: files, first: first, messages: (firstMessage, secondMessage)))
        } catch {
            failure = error.localizedDescription
        }
    }

    private func message(_ title: String, _ count: Int, _ text: Binding<String>, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 9, height: 9)
                Text(verbatim: title).bold()
                Text(count == 1 ? tr("1 cambio") : tr("\(count) cambios")).font(.caption).foregroundStyle(count == 0 ? Theme.warning : .secondary)
            }
            TextField("Mensaje", text: text, axis: .vertical).accessibilityLabel(tr("Mensaje: \(title)")).lineLimit(2...4).textFieldStyle(.roundedBorder)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Changes

    private func toggle(_ file: SplitFile, _ piece: Int) { first[file.id, default: []].formSymmetricDifference([piece]) }

    private func badge(_ isFirst: Bool) -> some View {
        Text(isFirst ? "Primero" : "Segundo").font(.caption.bold()).foregroundStyle(isFirst ? Self.colors.first : Self.colors.second)
            .padding(.horizontal, 8).padding(.vertical, 2).background((isFirst ? Self.colors.first : Self.colors.second).opacity(0.18), in: .capsule)
    }

    private func file(_ file: SplitFile) -> some View {
        let chosen = first[file.id] ?? [], isAll = chosen.count == file.pieces
        return VStack(alignment: .leading, spacing: 6) {
            Button { first[file.id] = isAll ? [] : Set(0..<file.pieces) } label: {
                HStack(spacing: 8) {
                    Image(systemName: file.change.kind.symbol).font(.caption.bold()).foregroundStyle(file.change.kind.color).frame(width: 16)
                    Text(verbatim: file.change.originalPath.map { "\($0) → \(file.change.path)" } ?? file.change.path).bold().lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if isAll || chosen.isEmpty { badge(isAll) } else { Text("Repartido").font(.caption.bold()).foregroundStyle(.secondary) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).help("Pasar el archivo entero al otro commit")
            if let comparison = file.comparison {
                ForEach(comparison.blocks) { block in piece(file, comparison, block, chosen.contains(block.id)) }
            }
        }
    }

    private func piece(_ file: SplitFile, _ comparison: Comparison, _ block: Comparison.Block, _ isFirst: Bool) -> some View {
        let color = isFirst ? Self.colors.first : Self.colors.second
        let lines = comparison.left[block.left].map { ("−", $0) } + comparison.right[block.right].map { ("+", $0) }
        let highlighter = SyntaxHighlighter(fileName: file.change.path)
        return Button { toggle(file, block.id) } label: {
            HStack(alignment: .top, spacing: 10) {
                color.frame(width: 4)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.prefix(14).enumerated()), id: \.offset) { _, line in
                        HStack(spacing: 6) {
                            Text(verbatim: line.0).foregroundStyle(line.0 == "+" ? Theme.added : Theme.removed)
                            Text(CodeText(text: line.1.text, highlighter: highlighter).styled).lineLimit(1)
                        }
                    }
                    if lines.count > 14 { Text("y \(lines.count - 14) más").foregroundStyle(.secondary) }
                }
                .font(.system(size: 12, design: .monospaced)).padding(.vertical, 5)
                Spacer(minLength: 0)
                badge(isFirst).padding(5)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(color.opacity(0.08), in: .rect(cornerRadius: 6)).clipShape(.rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).padding(.leading, 24)
        .accessibilityLabel(tr("Cambio \(block.id + 1) de \(file.change.path)")).accessibilityValue(isFirst ? tr("Primero") : tr("Segundo"))
    }
}
