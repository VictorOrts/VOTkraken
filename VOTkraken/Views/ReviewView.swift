import SwiftUI

/// Centre area of the review section when no file is open.
struct ReviewOverview: View {
    let store: RepositoryStore
    @State private var base = ""
    @State private var head = ""

    private var names: [String] {
        store.references.branches.map(\.name) + store.references.remoteBranches.map(\.fullName)
    }

    var body: some View {
        if let review = store.review {
            VStack(spacing: 14) {
                Image(systemName: "text.magnifyingglass").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.accent)
                Text(review.title).font(.title2.bold()).multilineTextAlignment(.center)
                Text("\(review.baseName) ← \(review.headName)").font(.body.monospaced()).foregroundStyle(.secondary)
                ProgressView(value: Double(store.draft.viewed.count), total: Double(max(store.reviewFiles.count, 1))) {
                    Text("Vistos \(store.draft.viewed.count) de \(store.reviewFiles.count)")
                }
                .frame(width: 280)
                if let body = review.pullRequest?.body, !body.isEmpty {
                    ScrollView { Text(body).textSelection(.enabled).frame(maxWidth: 620, alignment: .leading) }
                        .frame(maxHeight: 260)
                }
                Text(store.reviewFiles.isEmpty ? "No hay cambios entre estas ramas."
                     : "Elige un archivo. En el diff, pulsa el número de una línea para comentarla.")
                    .foregroundStyle(.secondary)
            }
            .padding(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("Revisar una rama").font(.title2.bold())
                Text("Compara lo que aporta una rama desde que se separó de otra. Los comentarios se guardan en local.")
                    .foregroundStyle(.secondary)
                Form {
                    Picker("Base", selection: $base) { ForEach(names, id: \.self) { Text($0).tag($0) } }
                    Picker("Rama", selection: $head) { ForEach(names, id: \.self) { Text($0).tag($0) } }
                }
                Button("Empezar revisión") { Task { await store.startReview(base: base, head: head) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(base.isEmpty || head.isEmpty || base == head)
            }
            .frame(width: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if base.isEmpty { base = store.references.defaultBranch ?? names.first ?? "" }
                if head.isEmpty { head = store.currentBranch?.name ?? names.first ?? "" }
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
                TextField("Resumen de la revisión", text: $summary, axis: .vertical)
                    .lineLimit(3...6)
                    .textFieldStyle(.roundedBorder)
                Picker("Veredicto", selection: $verdict) {
                    ForEach(ReviewVerdict.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Button { isConfirming = true } label: { Text("Enviar a GitHub…").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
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
            Text("\(verdict.title), con \(store.draft.comments.count) comentarios en líneas. Será visible en GitHub.")
        }
    }
}

struct CommentBubble: View {
    let comment: ReviewComment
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
        .padding(.leading, 112).padding(.trailing, 12).padding(.vertical, 4)
    }
}

struct CommentEditor: View {
    let save: (String) -> Void
    let cancel: () -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            TextField("Comentario", text: $text, axis: .vertical).lineLimit(3...10).textFieldStyle(.roundedBorder)
                .focused($isFocused)
            HStack {
                Button("Cancelar", action: cancel)
                Button("Añadir") { save(text) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.allSatisfy(\.isWhitespace))
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(Theme.raised, in: .rect(cornerRadius: 6))
        .padding(.leading, 112).padding(.trailing, 12).padding(.vertical, 4)
        .onAppear { isFocused = true }
    }
}
