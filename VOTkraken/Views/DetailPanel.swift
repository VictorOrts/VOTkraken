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

    private var files: [FileSelection] {
        let own = detail.files.map { FileSelection(file: $0, source: .commit(detail.commit.hash)) }
        guard detail.commit.parents.count == 3 else { return own }
        // Untracked files of a stash live in its third parent.
        return own + store.stashUntracked.map { FileSelection(file: $0, source: .commit(detail.commit.parents[2])) }
    }

    private var message: some View {
        let text = CommitText(detail.message)
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: text.title).font(.title3.weight(.semibold))
            let body = text.credits.body
            if !body.isEmpty { Text(verbatim: body).foregroundStyle(.secondary) }
        }
        .textSelection(.enabled)
    }

    private var author: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Avatar(name: detail.commit.author, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: detail.commit.author).fontWeight(.semibold)
                    Text(verbatim: detail.commit.email).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1).textSelection(.enabled)
            }
            let coauthors = CommitText(detail.message).credits.coauthors
            if !coauthors.isEmpty {
                HStack(spacing: 6) {
                    HStack(spacing: -5) { ForEach(coauthors.prefix(4), id: \.self) { Avatar(name: $0, size: 18) } }
                    Text("Con \(coauthors.formatted(.list(type: .and)))").font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).textSelection(.enabled)
                }
            }
            Text(detail.commit.date, format: .dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            signature.font(.caption)
            HStack(spacing: 6) {
                Button { ExternalApp.copy(detail.commit.hash) } label: {
                    Label(detail.commit.shortHash, systemImage: "doc.on.doc").font(.caption.monospaced())
                }
                .help("Copiar SHA").accessibilityLabel("Copiar SHA")
                ForEach(detail.commit.parents, id: \.self) { parent in
                    Button("Padre \(parent.prefix(7))") { Task { await store.select(.commit(parent)) } }.font(.caption)
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.background, in: .rect(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(Theme.border) }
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
                message
                author
                ExplanationCard(client: store.client, head: detail.commit.hash).id(detail.commit.hash)
                Divider()
                HStack(spacing: 10) {
                    Text(fileCount(files.count)).font(.headline)
                    ChangeSummary(files: files.map(\.file))
                    Spacer()
                    FileListModeButton()
                }
                FileList(store: store, files: files).equatable().padding(.horizontal, -8)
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
                Circle().fill(source == .staged ? Theme.added : Theme.orange).frame(width: 8, height: 8).accessibilityHidden(true)
                Text("\(title) · \(files.count)").font(.headline)
                Spacer()
                if !files.isEmpty { FileListModeButton() }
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
                FileList(store: store, files: files.map { FileSelection(file: $0, source: source) }).equatable()
                    .padding(.horizontal, 6)
            } }
        }
        .frame(maxHeight: files.isEmpty ? nil : .infinity)
    }

    private var messageTools: some View {
        HStack(spacing: 12) {
            writerButton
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
        }
        .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.borderless).fixedSize(horizontal: false, vertical: true)
        .task(id: store.status.headHash) {
            recentMessages = (try? await store.client.recentMessages()) ?? []
            template = await store.client.commitTemplate()
        }
    }

    @ViewBuilder private var writerButton: some View {
        switch CommitWriter.availability {
        case .unsupported: EmptyView()
        case .notReady(let reason):
            Button("Escribir el mensaje", systemImage: "sparkles") {}.disabled(true).help(reason)
        case .ready:
            if store.isWritingMessage {
                Button { store.cancelWriting() } label: { ProgressView().controlSize(.mini) }
                    .help("Escribiendo el mensaje. Pulsa para cancelar.").accessibilityLabel("Cancelar la escritura del mensaje")
            } else {
                Button("Escribir el mensaje", systemImage: "sparkles") { store.writeMessage() }
                    .labelStyle(.titleAndIcon)
                    .disabled(!store.canWriteMessage)
                    .help("Propone un mensaje a partir de los archivos preparados, con el modelo de Apple. Nada sale del Mac. Los commits grandes se leen por partes y tardan unos 20 segundos.")
            }
            if store.replacedMessage != nil {
                Button("Volver a mi mensaje", systemImage: "arrow.uturn.backward") { store.restoreMessage() }
                    .help("Volver a mi mensaje")
            }
        }
    }

    /// Title and description apart, as git keeps them.
    private var messageFields: some View {
        let title = Binding { CommitText(store.commitMessage).title } set: { value in
            // A pasted message brings its own description.
            let pasted = CommitText(value)
            var text = CommitText(store.commitMessage)
            text.title = pasted.title
            if !pasted.body.isEmpty { text.body = pasted.body + (text.body.isEmpty ? "" : "\n" + text.body) }
            store.commitMessage = text.message
        }
        let body = Binding { CommitText(store.commitMessage).body } set: { value in
            var text = CommitText(store.commitMessage)
            text.body = value
            store.commitMessage = text.message
        }
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                TextField("Título del commit", text: title).accessibilityLabel("Mensaje del commit").fontWeight(.medium)
                if !title.wrappedValue.isEmpty {
                    Text("\(title.wrappedValue.count)").font(.caption.monospacedDigit())
                        .foregroundStyle(title.wrappedValue.count > 72 ? Theme.warning : .secondary)
                        .help("Letras del título. Con más de 72, GitHub lo corta.")
                }
            }
            .padding(8)
            Theme.border.frame(height: 1)
            TextField("Descripción (opcional)", text: body, axis: .vertical).accessibilityLabel("Descripción del commit")
                .lineLimit(3...8).padding(8)
        }
        .textFieldStyle(.plain)
        .background(Theme.background, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.border) }
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            messageFields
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
            .mainButton()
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
    /// `nil` in a flat list, where the folder is part of the row.
    var depth: Int?
    @State private var isHovering = false

    private var file: FileChange { selection.file }

    var body: some View {
        HStack(spacing: 8) {
            Button { Task { await store.show(selection) } } label: {
                HStack(spacing: 8) {
                    Image(systemName: file.kind.symbol).font(.system(size: 9, weight: .heavy)).foregroundStyle(file.kind.color)
                        .frame(width: 18, height: 18)
                        .background(file.kind.color.opacity(0.16), in: .rect(cornerRadius: 5))
                        .accessibilityLabel(file.kind.label)
                    Text(file.fileName).lineLimit(1).layoutPriority(1)
                    if depth == nil {
                        Text(file.directory).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            // The button on the right only shows up with the mouse.
            .accessibilityActions {
                switch selection.source {
                case .unstaged: Button("Preparar") { Task { await store.stage([file]) } }
                case .staged: Button("Quitar de preparados") { Task { await store.unstage([file]) } }
                case .commit, .range, .files: EmptyView()
                }
            }
            if isHovering, !store.isBusy {
                switch selection.source {
                case .unstaged: Button("Preparar") { Task { await store.stage([file]) } }.controlSize(.small)
                case .staged: Button("Quitar") { Task { await store.unstage([file]) } }.controlSize(.small)
                case .commit, .range, .files: EmptyView()
                }
            }
        }
        .padding(.leading, 8 + CGFloat(depth ?? 0) * 14).padding(.trailing, 8)
        .frame(height: 28)
        .background(store.selectedFile == selection ? Theme.accent.opacity(0.25) : isHovering ? Theme.raised : .clear,
                    in: .rect(cornerRadius: 6))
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
            case .range, .files: EmptyView()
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
            if file.kind != .conflicted {
                Button("Comparar") { Task { await store.openDiffTool(selection) } }
            }
            if file.kind != .untracked, file.kind != .conflicted {
                Button("Ver su historia con Tinta") { store.openInk(selection) }
            }
            if file.kind != .deleted {
                Button("Comparar con otro archivo…") { store.sheet = .compare(with: store.client.url(file.path)) }
            }
            Button("Copiar ruta") { ExternalApp.copy(file.path) }
            Button("Mostrar en Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([store.client.root.appendingPathComponent(file.path)])
            }
        }
    }
}
