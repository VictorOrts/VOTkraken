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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !store.status.isClean {
                    Button("Ver \(fileCount(store.status.changedFileCount)) sin commit") {
                        Task { await store.select(.wip) }
                    }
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
                    HStack {
                        ForEach(detail.commit.parents, id: \.self) { parent in
                            Button("Padre \(parent.prefix(7))") { Task { await store.select(.commit(parent)) } }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                .textSelection(.enabled)
                Divider()
                Text("Cambios: \(fileCount(detail.files.count))").font(.headline)
                LazyVStack(spacing: 0) {
                    ForEach(detail.files) { file in
                        FileRow(store: store, selection: FileSelection(file: file, source: .commit(detail.commit.hash)))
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

    private var willPush: Bool { pushAfterCommit && store.canPushAfterCommit }

    private var commitTitle: String {
        if store.isAmending { return "Corregir commit" }
        return (willPush ? "Commit y push de " : "Commit de ") + fileCount(store.status.staged.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            section("Sin preparar", files: store.status.unstaged, source: .unstaged, button: "Preparar todo") {
                await store.stage(store.status.unstaged)
            }
            Divider()
            section("Preparados", files: store.status.staged, source: .staged, button: "Quitar todo") {
                await store.unstage(store.status.staged)
            }
            Divider()
            commitBox
        }
    }

    private func section(_ title: String, files: [FileChange], source: DiffSource, button: String,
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
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(files) { FileRow(store: store, selection: FileSelection(file: $0, source: source)) }
                }
                .padding(.horizontal, 6)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Mensaje del commit", text: $store.commitMessage, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(4...8)
                .padding(8)
                .background(Theme.background, in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.border) }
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
            case .commit, .range: EmptyView()
            }
            Button("Mostrar en Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([store.client.root.appendingPathComponent(file.path)])
            }
        }
    }
}
