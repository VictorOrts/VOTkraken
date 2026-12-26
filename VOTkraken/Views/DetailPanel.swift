import SwiftUI

struct DetailPanel: View {
    let store: RepositoryStore

    var body: some View {
        Group {
            switch store.selection {
            case _ where store.workspace == .review: ReviewPanel(store: store)
            case .wip: StagingPanel(store: store)
            case .commit:
                if let detail = store.detail { CommitPanel(store: store, detail: detail) } else { ProgressView() }
            case nil: Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
    }
}

private struct CommitPanel: View {
    let store: RepositoryStore
    let detail: CommitDetail
    @State private var showsTree = false

    private var stash: Stash? { store.stashes.first { $0.hash == detail.commit.hash } }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Contenido", selection: $showsTree) {
                Text("Cambios").tag(false)
                Text("Todos los archivos").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .padding(.horizontal, 14).padding(.top, 10)
            if showsTree { FileTreePanel(store: store, hash: detail.commit.hash) } else { changes }
        }
    }

    @ViewBuilder
    private var signature: some View {
        switch store.signature {
        case .none: EmptyView()
        case .good(let signer): Label("Firma válida\(signer.isEmpty ? "" : tr(" de \(signer)"))", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.added)
        case .bad: Label("Firma no válida", systemImage: "xmark.seal.fill").foregroundStyle(Theme.removed)
        case .unverified: Label("Firmado, sin poder comprobarlo", systemImage: "seal").foregroundStyle(.secondary)
        }
    }

    private var changes: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let stash {
                    HStack {
                        Button("Aplicar") { Task { await store.apply(stash) } }
                        Button("Recuperar (pop)") { Task { await store.pop(stash) } }
                        Spacer()
                        Button("Eliminar…", role: .destructive) { store.confirmDrop(stash) }
                    }
                    .disabled(store.isBusy)
                }
                Text(detail.message).textSelection(.enabled)
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    Text(detail.commit.author).bold()
                    Text(detail.commit.email).foregroundStyle(.secondary)
                    Text(detail.commit.date, format: .dateTime.day().month(.wide).year().hour().minute())
                        .foregroundStyle(.secondary)
                    Text(detail.commit.hash).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    signature.font(.caption)
                    HStack {
                        ForEach(detail.commit.parents, id: \.self) { parent in
                            Button("Padre \(parent.prefix(7))") { Task { await store.select(.commit(parent)) } }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                .textSelection(.enabled)
                Divider()
                Text("Cambios: \(fileCount(detail.files.count + store.stashUntracked.count))").font(.headline)
                LazyVStack(spacing: 0) {
                    ForEach(detail.files) { file in
                        FileRow(store: store, selection: FileSelection(file: file, source: .commit(detail.commit.hash)))
                    }
                    if detail.commit.parents.count == 3 {
                        ForEach(store.stashUntracked) { file in
                            FileRow(store: store, selection: FileSelection(file: file, source: .commit(detail.commit.parents[2])))
                        }
                    }
                }
            }
            .padding(14)
        }
    }
}

private struct StagingPanel: View {
    @Bindable var store: RepositoryStore
    @AppStorage("pushAfterCommit") private var pushAfterCommit = false

    @State private var recentMessages: [String] = []
    @State private var template: String?

    /// Other people in the loaded history, most recent first.
    private var coauthors: [String] {
        var seen: Set<String> = []
        return store.graph.rows.lazy.map(\.commit).filter { !$0.isWIP && seen.insert($0.email).inserted }
            .prefix(15).map { "\($0.author) <\($0.email)>" }
    }

    private func addCoauthor(_ person: String) {
        let line = "Co-authored-by: \(person)"
        guard !store.commitMessage.contains(line) else { return }
        // Trailers go together after a blank line.
        let hasTrailers = store.commitMessage.split(separator: "\n").last?.hasPrefix("Co-authored-by: ") == true
        store.commitMessage += (hasTrailers ? "\n" : "\n\n") + line
    }

    private var willPush: Bool { pushAfterCommit && store.canPushAfterCommit }

    private var commitTitle: String {
        if store.isAmending { return tr("Corregir commit") }
        return (willPush ? tr("Commit y push de ") : tr("Commit de ")) + fileCount(store.status.staged.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            section(tr("Sin preparar"), files: store.status.unstaged, source: .unstaged, button: tr("Preparar todo"),
                    empty: tr("Todo está preparado")) {
                await store.stage(store.status.unstaged)
            }
            Divider()
            section(tr("Preparados"), files: store.status.staged, source: .staged, button: tr("Quitar todo"),
                    empty: tr("Prepara archivos para incluirlos en el commit")) {
                await store.unstage(store.status.staged)
            }
            Divider()
            commitBox
        }
    }

    private func section(_ title: String, files: [FileChange], source: DiffSource, button: String, empty: String,
                         action: @escaping () async -> Void) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(title) · \(files.count)").font(.headline)
                Spacer()
                Button(button) { Task { await action() } }
                    .controlSize(.small)
                    .disabled(files.isEmpty || store.isBusy)
            }
            .padding(10)
            // An empty list gives its space to the other one.
            if files.isEmpty {
                Text(empty).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .bottom], 10)
            } else { ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(files) { FileRow(store: store, selection: FileSelection(file: $0, source: source)) }
                }
                .padding(.horizontal, 6)
            } }
        }
        .frame(maxHeight: files.isEmpty ? nil : .infinity)
    }

    private var messageTools: some View {
        let length = store.commitMessage.prefix { $0 != "\n" }.count
        return HStack {
            Menu("Mensajes recientes", systemImage: "clock") {
                ForEach(recentMessages, id: \.self) { message in
                    Button(String(message.prefix { $0 != "\n" }.prefix(70))) { store.commitMessage = message }
                }
            }
            .disabled(recentMessages.isEmpty).help("Mensajes recientes")
            Menu("Coautores", systemImage: "person.2") {
                ForEach(coauthors, id: \.self) { person in Button(person) { addCoauthor(person) } }
            }
            .help("Añadir un coautor")
            if let template {
                Button("Plantilla", systemImage: "doc.text") { store.commitMessage = template }.help("Usar la plantilla de git")
            }
            Spacer()
            if length > 0 {
                Text("\(length)").monospacedDigit().foregroundStyle(length > 72 ? Theme.warning : .secondary)
                    .help("Letras del título. Con más de 72, GitHub lo corta.")
            }
        }
        .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.borderless).fixedSize(horizontal: false, vertical: true)
        .font(.caption)
        .task(id: store.status.headHash) {
            recentMessages = (try? await store.client.recentMessages()) ?? []
            template = await store.client.commitTemplate()
        }
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Mensaje del commit", text: $store.commitMessage, axis: .vertical).accessibilityLabel("Mensaje del commit")
                .textFieldStyle(.plain)
                .lineLimit(4...8)
                .padding(8)
                .background(Theme.background, in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.border) }
            messageTools
            Toggle("Corregir el último commit (amend)", isOn: Binding(
                get: { store.isAmending }, set: { value in Task { await store.setAmending(value) } }
            ))
            .disabled(store.status.headHash == nil || store.operation != nil)
            Toggle("Hacer push después del commit", isOn: $pushAfterCommit)
                .disabled(!store.canPushAfterCommit)
                .help(store.remotes.isEmpty ? "Este repositorio no tiene ningún remoto"
                      : store.isAmending ? "No disponible al corregir un commit" : "Envía la rama actual al remoto")
            Button { Task { await store.commit(pushing: willPush) } } label: {
                Text(commitTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!store.canCommit)
        }
        .padding(12)
    }
}

struct FileRow: View {
    let store: RepositoryStore
    let selection: FileSelection
    @State private var isHovering = false

    private var file: FileChange { selection.file }

    var body: some View {
        HStack(spacing: 8) {
            Button { Task { await store.show(selection) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: file.kind.symbol).font(.caption.bold()).foregroundStyle(file.kind.color)
                        .frame(width: 14)
                        .accessibilityLabel(file.kind.label)
                    Text(file.fileName).lineLimit(1).layoutPriority(1)
                    Text(file.directory).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isHovering, !store.isBusy {
                switch selection.source {
                case .unstaged: Button("Preparar") { Task { await store.stage([file]) } }.controlSize(.small)
                case .staged: Button("Quitar") { Task { await store.unstage([file]) } }.controlSize(.small)
                case .commit, .range: EmptyView()
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(store.selectedFile == selection ? Theme.accent.opacity(0.25) : isHovering ? Theme.raised : .clear,
                    in: .rect(cornerRadius: 5))
        .onHover { isHovering = $0 }
        .help(file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
        .contextMenu {
            switch selection.source {
            case .unstaged:
                Button("Preparar") { Task { await store.stage([file]) } }
                if file.kind != .conflicted {
                    Button("Descartar cambios…", role: .destructive) { store.confirmDiscard(file) }
                }
            case .staged: Button("Quitar de preparados") { Task { await store.unstage([file]) } }
            case .commit(let hash): Button("Restaurar esta versión…") { store.confirmRestore(file.path, from: hash) }.disabled(file.kind == .deleted)
            case .range: EmptyView()
            }
            if file.kind == .untracked {
                Menu("Ignorar") {
                    Button("Este archivo") { Task { await store.ignore(GitClient.ignorePattern(for: file.path)) } }
                    if case let type = (file.path as NSString).pathExtension, !type.isEmpty {
                        Button("Todos los .\(type)") { Task { await store.ignore("*.\(type)") } }
                    }
                    if !file.directory.isEmpty {
                        Button("La carpeta \(file.directory)/") { Task { await store.ignore(GitClient.ignorePattern(for: file.directory) + "/") } }
                    }
                }
            }
            Divider()
            Button("Abrir en el editor") { ExternalApp.openInEditor(store.client.root.appendingPathComponent(file.path)) }
            if ![.untracked, .conflicted].contains(file.kind) {
                Button("Comparar con herramienta externa") { Task { await store.openDiffTool(selection) } }
            }
            Button("Copiar ruta") { ExternalApp.copy(file.path) }
            Button("Mostrar en Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([store.client.root.appendingPathComponent(file.path)])
            }
        }
    }
}
