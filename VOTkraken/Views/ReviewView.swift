import SwiftUI

/// Centre area of the review section when no file is open.
struct ReviewOverview: View {
    let store: RepositoryStore
    @State private var base = ""
    @State private var head = ""
    @State private var isDirect = false

    private var names: [String] {
        store.references.branches.map(\.name) + store.references.remoteBranches.map(\.fullName)
    }

    var body: some View {
        if let review = store.review {
            if review.pullRequest != nil {
                PullRequestOverview(store: store, review: review)
            } else {
            VStack(spacing: 14) {
                Image(systemName: "text.magnifyingglass").font(.system(size: 40, weight: .light)).foregroundStyle(Workspace.review.color)
                Text(review.title).font(.title2.bold()).multilineTextAlignment(.center)
                BranchPath(source: review.headName, target: review.baseName).foregroundStyle(.secondary)
                ProgressView(value: Double(store.draft.viewed.count), total: Double(max(store.reviewFiles.count, 1))) {
                    Text("Vistos \(store.draft.viewed.count) de \(store.reviewFiles.count)")
                }
                .tint(store.draft.viewed.count >= store.reviewFiles.count ? Theme.added : Workspace.review.color)
                .frame(width: 280)
                Text(store.reviewFiles.isEmpty ? "No hay cambios entre estas ramas."
                     : "Elige un archivo. En el diff, pulsa el número de una línea para comentarla.")
                    .foregroundStyle(.secondary)
                if !store.reviewFiles.isEmpty {
                    ExplanationCard(client: store.client, base: review.mergeBase, head: review.headHash).id(review.key).frame(maxWidth: 520)
                }
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                TintedLabel(tr("Revisar una rama"), Workspace.review.symbol, Workspace.review.color).font(.title2.bold())
                Text("Compara lo que aporta una rama desde que se separó de otra. Los comentarios se guardan en local.")
                    .foregroundStyle(.secondary)
                Form {
                    Picker("Base", selection: $base) { ForEach(names, id: \.self) { Text($0).tag($0) } }
                    Picker("Rama", selection: $head) { ForEach(names, id: \.self) { Text($0).tag($0) } }
                    Toggle("Comparar directamente", isOn: $isDirect)
                        .help("Todas las diferencias entre las dos, no solo lo que aporta la rama")
                }
                Button("Empezar revisión") { Task { await store.startReview(base: base, head: head, isDirect: isDirect) } }
                    .mainButton()
                    .disabled(base.isEmpty || head.isEmpty || base == head)
                if names.count < 2 { Text("Solo hay una rama. Crea otra para poder compararlas.").foregroundStyle(Theme.warning) }
            }
            .frame(width: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if base.isEmpty { base = store.references.defaultBranch ?? names.first ?? "" }
                if head.isEmpty { 
                    // Comparing a branch with itself says nothing.
                    let current = store.currentBranch?.name
                    head = (current == base ? nil : current) ?? names.first { $0 != base && !$0.hasSuffix("/" + base) } ?? base
                }
            }
        }
    }
}

/// Files, comments and submission of the current review.
struct ReviewPanel: View {
    let store: RepositoryStore
    @State private var verdict = ReviewVerdict.comment
    @State private var summary = ""
    @State private var isConfirming = false
    @State private var isSending = false

    var body: some View {
        if let review = store.review {
            VStack(spacing: 0) {
                HStack {
                    Text("Archivos · \(store.reviewFiles.count)").font(.headline)
                    Spacer()
                    Button("Terminar") { store.endReview() }.controlSize(.small)
                }
                .padding(10)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.reviewFiles) { file in row(file, review) }
                    }
                    .padding(.horizontal, 6)
                }
                Divider()
                footer(review)
            }
        } else {
            Color.clear
        }
    }

    private func row(_ file: FileChange, _ review: ReviewTarget) -> some View {
        let isViewed = store.draft.viewed.contains(file.path)
        let comments = store.draft.comments.count { $0.path == file.path }
        return HStack(spacing: 4) {
            Toggle("Visto", isOn: Binding(get: { isViewed }, set: { _ in store.toggleViewed(file.path) }))
                .labelsHidden()
                .help("Marcar como visto")
            FileRow(store: store, selection: FileSelection(file: file, source: review.source)).opacity(isViewed ? 0.5 : 1)
            if comments > 0 { Label("\(comments)", systemImage: "text.bubble").font(.caption).foregroundStyle(Theme.accent) }
        }
    }

    private func footer(_ review: ReviewTarget) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Comentarios · \(store.draft.comments.count)").font(.headline)
                Spacer()
                Button("Copiar en Markdown") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.draft.markdown(for: review), forType: .string)
                }
                .controlSize(.small)
            }
            if review.pullRequest != nil {
                TextField("Resumen de la revisión", text: $summary, axis: .vertical).accessibilityLabel("Resumen de la revisión")
                    .lineLimit(3...6)
                    .textFieldStyle(.roundedBorder)
                Picker("Veredicto", selection: $verdict) {
                    ForEach(store.forgeFeatures?.verdicts ?? [.comment], id: \.self) { Text($0.title).tag($0) }
                }
                Button { isConfirming = true } label: { Text("Enviar a \(store.forgeName)…").frame(maxWidth: .infinity) }
                    .mainButton()
                    .disabled(isSending || (verdict != .approve && summary.isEmpty))
                    .help("Comentar y pedir cambios necesitan un resumen")
            }
        }
        .padding(12)
        .alert("¿Publicar la revisión en \(review.title)?", isPresented: $isConfirming) {
            Button("Publicar") {
                isSending = true
                Task {
                    if await store.submitReview(verdict, body: summary) { summary = "" }
                    isSending = false
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("\(verdict.title), con \(store.draft.comments.count) comentarios en líneas. Será visible en \(store.forgeName).")
        }
    }
}

struct CommentBubble: View {
    let comment: ReviewComment
    var indent: CGFloat = 112
    let delete: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "text.bubble.fill").foregroundStyle(Theme.accent)
            Text(comment.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button("Eliminar", systemImage: "trash", action: delete).labelStyle(.iconOnly).buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Eliminar comentario")
        }
        .padding(10)
        .background(Theme.raised, in: .rect(cornerRadius: 6))
        .padding(.leading, indent).padding(.trailing, indent > 0 ? 12 : 0).padding(.vertical, 4)
    }
}

struct CommentEditor: View {
    var indent: CGFloat = 112
    /// Returns whether it was saved; otherwise the text stays to try again.
    let save: (String) async -> Bool
    let cancel: () -> Void
    @State private var text = ""
    @State private var isSaving = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("Comentario", text: $text, axis: .vertical).accessibilityLabel("Comentario").lineLimit(3...10).textFieldStyle(.roundedBorder)
                .focused($isFocused)
            HStack {
                Button("Cancelar", action: cancel)
                Button("Añadir") {
                    isSaving = true
                    Task {
                        _ = await save(text)
                        isSaving = false
                    }
                }
                    .keyboardShortcut(.return, modifiers: .command)
                    .mainButton()
                    .disabled(isSaving || text.allSatisfy(\.isWhitespace))
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Theme.raised, in: .rect(cornerRadius: 6))
        .padding(.leading, indent).padding(.trailing, indent > 0 ? 12 : 0).padding(.vertical, 4)
        .onAppear { isFocused = true }
    }
}

/// Description, state, conversation and merge of a pull request.
private struct PullRequestOverview: View {
    let store: RepositoryStore
    let review: ReviewTarget
    @State private var isWriting = false

    /// GitHub adds an empty "commented" review for every loose line comment.
    private var reviews: [PublishedReview] {
        (store.conversation?.reviews ?? []).filter { $0.state != "COMMENTED" || $0.body?.isEmpty == false }
    }

    /// Threads whose line no longer exists, so the diff cannot show them.
    private var outdated: [PublishedComment] {
        (store.conversation?.lineComments ?? []).filter { $0.inReplyToId == nil && $0.line == nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(review.title).font(.title2.bold()).textSelection(.enabled)
                HStack(spacing: 8) {
                    Avatar(name: review.pullRequest?.user?.login ?? "?", size: 22)
                    Text(verbatim: review.pullRequest?.user?.login ?? "?")
                    BranchPath(source: review.headName, target: review.pullRequest?.base.ref ?? "").font(.callout)
                    Text("Vistos \(store.draft.viewed.count) de \(store.reviewFiles.count)")
                }
                .foregroundStyle(.secondary)
                MergeBar(store: store, review: review)
                ChecksCard(store: store)
                if let body = review.pullRequest?.body, !body.isEmpty { card { MarkdownText(text: body) } }
                if store.conversation == nil { ProgressView() }
                ForEach(reviews) { item in
                    card {
                        header(item.user, item.submittedAt, label(item.state))
                        if let body = item.body, !body.isEmpty { MarkdownText(text: body) }
                    }
                }
                ForEach(store.conversation?.comments ?? []) { comment in
                    card {
                        header(comment.user, comment.createdAt, "")
                        MarkdownText(text: comment.body ?? "")
                    }
                }
                if !outdated.isEmpty {
                    Text("Comentarios en código que ya cambió").font(.headline)
                    ForEach(outdated) { comment in
                        Text(comment.path ?? "").font(.caption.monospaced()).foregroundStyle(.secondary)
                        PublishedThread(store: store, first: comment, indent: 0)
                    }
                }
                if isWriting {
                    CommentEditor(indent: 0) { text in
                        let sent = await store.publishComment(text)
                        if sent { isWriting = false }
                        return sent
                    } cancel: { isWriting = false }
                } else {
                    Button("Comentar en \(store.forgeName)") { isWriting = true }
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task(id: review) { await store.followPullRequest() }
    }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: .rect(cornerRadius: 8))
    }

    private func header(_ user: PullRequest.User?, _ date: Date?, _ note: String) -> some View {
        HStack {
            Avatar(name: user?.login ?? "?", size: 22)
            Text(user?.login ?? tr("usuario eliminado")).bold()
            Text(note).foregroundStyle(note == tr("aprobó") ? Theme.added : Theme.warning)
            Spacer()
            if let date { Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func label(_ state: String) -> String {
        switch state {
        case "APPROVED": tr("aprobó")
        case "CHANGES_REQUESTED": tr("pidió cambios")
        case "DISMISSED": tr("revisión descartada")
        default: ""
        }
    }
}

private struct MergeBar: View {
    let store: RepositoryStore
    let review: ReviewTarget
    @State private var isLoading = false

    private var isWaiting: Bool { store.pendingMerge?.target == review }
    private var canMerge: Bool { store.mergeState?.canMerge == true && !store.hasNewCommits }

    private var message: (text: String, color: Color) {
        guard let state = store.mergeState else { return (tr("Comprobando…"), .secondary) }
        let runs = store.reviewChecks, isOpen = state.merged != true && !state.isClosed
        if isOpen, store.hasNewCommits { return (tr("La rama tiene commits nuevos"), Theme.warning) }
        // GitHub only says that something is missing; the checks say what.
        if isOpen, state.mergeable != false, runs.isRunning {
            let progress = tr("\(runs.finishedCount) de \(runs.count) terminados")
            if isWaiting { return (tr("Se fusionará sola cuando pasen los checks · \(progress)"), Theme.accent) }
            return (canMerge ? tr("Se puede fusionar, pero hay checks en curso · \(progress)") : tr("Esperando a los checks · \(progress)"), Theme.warning)
        }
        if isOpen, state.mergeable != false, !canMerge, let failed = runs.first(where: { $0.state == .failed }) {
            return (tr("Ha fallado «\(failed.name)»"), Theme.removed)
        }
        if isWaiting { return (tr("Se fusionará sola en cuanto \(store.forgeName) lo permita"), Theme.accent) }
        let (text, tone) = state.summary(store.forgeName)
        return switch tone {
        case .good: (text, Theme.added)
        case .warning: (text, Theme.warning)
        case .bad: (text, Theme.removed)
        case .neutral: (text, .secondary)
        }
    }

    var body: some View {
        HStack {
            Circle().fill(message.color).frame(width: 9, height: 9)
            Text(message.text)
            Spacer()
            if store.hasNewCommits {
                Button("Cargar los commits nuevos") { Task { await store.loadNewCommits() } }.disabled(store.isBusy)
            }
            Button("Actualizar") {
                isLoading = true
                Task { await store.loadConversation(); await store.refreshPullRequest(); isLoading = false }
            }
            .disabled(isLoading)
            if isWaiting {
                Button("No fusionar") { store.cancelPendingMerge() }.help("Deja de esperar a los checks")
            } else {
                Menu("Fusionar…") {
                    if canMerge { methods { store.confirmMerge($0) } }
                    if store.canWaitToMerge { Section("Cuando pasen los checks") { methods { store.confirmMergeWhenReady($0) } } }
                }
                .fixedSize()
                .disabled(!canMerge && !store.canWaitToMerge || store.isBusy)
            }
        }
        .padding(12)
        .background(message.color.opacity(0.12), in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(message.color.opacity(0.35)) }
    }

    private func methods(_ action: @escaping (MergeMethod) -> Void) -> some View {
        ForEach(store.forgeFeatures?.mergeMethods ?? [], id: \.self) { method in Button(method.title) { action(method) } }
    }
}

/// A line comment from GitHub with its replies.
struct PublishedThread: View {
    let store: RepositoryStore
    let first: PublishedComment
    var indent: CGFloat = 112
    @State private var isReplying = false
    @State private var showsResolved = false

    var body: some View {
        let replies = (store.conversation?.lineComments ?? []).filter { $0.inReplyToId == first.id }
        VStack(alignment: .leading, spacing: 10) {
            if first.isResolved == true, !showsResolved {
                Button("Conversación resuelta · \(replies.count + 1)", systemImage: "checkmark.circle") { showsResolved = true }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Mostrar la conversación")
            } else { content(replies) }
        }
        .font(.callout)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.panel, in: .rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.accent.opacity(0.4)) }
        .padding(.leading, indent).padding(.trailing, indent > 0 ? 12 : 0).padding(.vertical, 4)
    }

    private func content(_ replies: [PublishedComment]) -> some View {
        Group {
            ForEach([first] + replies) { comment in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Avatar(name: comment.user?.login ?? "?", size: 18)
                        Text(comment.user?.login ?? tr("usuario eliminado")).bold()
                        Text(comment.createdAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                    }
                    MarkdownText(text: comment.body ?? "")
                }
            }
            if isReplying {
                CommentEditor(indent: 0) { text in
                    let sent = await store.publishComment(text, replyingTo: first)
                    if sent { isReplying = false }
                    return sent
                } cancel: { isReplying = false }
            } else {
                HStack {
                    Button("Responder en \(store.forgeName)") { isReplying = true }
                    if let suggestion = Suggestion(first), let path = first.path {
                        Button("Aplicar sugerencia") { Task { await store.apply(suggestion, to: path) } }.disabled(store.isBusy)
                            .help("Cambia el archivo en tu copia; el commit lo haces tú")
                    }
                    if let isResolved = first.isResolved {
                        Button(isResolved ? "Reabrir" : "Marcar como resuelto") { Task { await store.setResolved(!isResolved, first) } }
                    }
                }
                .controlSize(.small)
            }
        }
    }
}
