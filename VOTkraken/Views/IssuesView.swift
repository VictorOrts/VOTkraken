import SwiftUI

struct IssuesView: View {
    let store: RepositoryStore
    @State private var selected: Int?
    @State private var isCreating = false

    var body: some View {
        if store.forgeRemote == nil || store.forgeFeatures?.issues == false {
            NoForgeView(store: store, workspace: .issues, reason: Text("Añade un remoto de GitHub o GitLab para ver sus issues."))
        } else {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: Workspace.issues.symbol).foregroundStyle(Workspace.issues.color).accessibilityHidden(true)
                    ItemSearch(prompt: "Buscar issues", query: store.issueQuery, isLoading: store.isLoadingIssues) { await store.loadIssues($0) }
                    Spacer()
                    Button("Actualizar") { Task { await store.loadIssues() } }
                    Button("Nueva issue…") { isCreating = true }.mainButton()
                }
                .padding(.horizontal, 12).frame(height: 44).background(Theme.panel)
                if let error = store.issuesError {
                    ContentUnavailableView {
                        Label("No se pudieron cargar", systemImage: "wifi.exclamationmark")
                    } description: { Text(error) } actions: { SettingsLink { Text("Abrir Ajustes") } }
                } else if store.issues == nil {
                    ProgressView().frame(maxHeight: .infinity)
                } else {
                    HSplitView {
                        list.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                        detail.frame(minWidth: 280, idealWidth: 420, maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel)
                    }
                }
            }
            .sheet(isPresented: $isCreating) { CreateIssueSheet(store: store).sheetStyle() }
        }
    }

    private var list: some View {
        let shown = store.issues ?? []
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(shown) { issue in
                    Button { selected = issue.number } label: {
                        HStack(spacing: 12) {
                            ItemIcon(symbol: issue.isOpen ? "smallcircle.filled.circle" : "checkmark.circle", color: issue.isOpen ? Theme.added : Theme.violet)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(issue.title).bold().lineLimit(1)
                                    ForEach(issue.labels.prefix(3), id: \.self) { ForgeTag(text: $0.name, color: Theme.label($0.name)) }
                                    if !issue.isOpen { ForgeTag(text: tr("Cerrada"), color: Theme.violet) }
                                }
                                Text("#\(String(issue.number)) · \(issue.user?.login ?? tr("usuario eliminado")) · \(issue.updatedAt.formatted(.relative(presentation: .named))) · \(issue.comments == 1 ? tr("1 comentario") : tr("\(issue.comments) comentarios"))")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(selected == issue.number ? Theme.accent.opacity(0.2) : .clear)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                if store.hasMoreIssues { LoadMoreButton { await store.loadMoreIssues() } }
            }
        }
        .overlay { if shown.isEmpty, !store.hasMoreIssues { ContentUnavailableView("No hay issues que mostrar", systemImage: "checkmark.circle") } }
    }

    @ViewBuilder
    private var detail: some View {
        if let issue = store.issues?.first(where: { $0.number == selected }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(issue.title).font(.title3.bold()).textSelection(.enabled)
                    HStack(spacing: 6) {
                        ForgeTag(text: issue.isOpen ? tr("Abierta") : tr("Cerrada"), color: issue.isOpen ? Theme.added : Theme.violet)
                        ForEach(issue.labels, id: \.self) { ForgeTag(text: $0.name, color: Theme.label($0.name)) }
                    }
                    if let people = issue.assignees, !people.isEmpty {
                        Text(tr("Asignada a ") + people.map(\.login).joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Crear rama") { Task { await store.createBranch(for: issue) } }
                            .help(issue.branchName).disabled(store.isBusy)
                        ItemEditMenu(store: store, item: .issue(issue), labels: issue.labels.map(\.name), assignees: issue.assignees ?? [], isOpen: issue.isOpen)
                        Link("Abrir en \(store.forgeName)", destination: issue.htmlUrl)
                    }
                    Divider()
                    MarkdownText(text: issue.body ?? tr("Sin descripción."))
                    IssueComments(store: store, issue: issue).id(issue.number)
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("Elige una issue").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What has been said about an issue, and a place to answer.
private struct IssueComments: View {
    let store: RepositoryStore
    let issue: Issue
    @State private var comments: [PublishedComment]?
    @State private var failure: String?
    @State private var isWriting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(comments.map { tr("Comentarios · \($0.count)") } ?? tr("Comentarios")).font(.headline)
                if comments == nil, failure == nil { ProgressView().controlSize(.small) }
            }
            if let failure {
                HStack {
                    Text(failure).foregroundStyle(Theme.removed).textSelection(.enabled)
                    Button("Reintentar") { Task { await load() } }
                }
            }
            if comments?.isEmpty == true { Text("Todavía no hay comentarios.").foregroundStyle(.secondary) }
            ForEach(comments ?? []) { comment in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Avatar(name: comment.user?.login ?? "?", size: 18)
                        Text(comment.user?.login ?? tr("usuario eliminado")).bold()
                        Text(comment.createdAt, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                    }
                    MarkdownText(text: comment.body ?? "")
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.background, in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border) }
                .accessibilityElement(children: .contain)
            }
            if isWriting {
                CommentEditor(indent: 0) { text in
                    let sent = await store.comment(on: issue, text)
                    if sent {
                        isWriting = false
                        await load()
                        // The list says how many there are.
                        Task { await store.loadIssues() }
                    }
                    return sent
                } cancel: { isWriting = false }
            } else {
                Button("Comentar en \(store.forgeName)") { isWriting = true }
            }
        }
        .padding(.top, 6)
        // Also when someone else has written since.
        .task(id: issue.updatedAt) { await load() }
    }

    private func load() async {
        do {
            let loaded = try await store.comments(of: issue)
            if !Task.isCancelled { (comments, failure) = (loaded, nil) }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }
}

/// Inline Markdown, headings and bullets; anything else keeps its plain text.
struct MarkdownText: View {
    let text: String

    /// Anyone can write a comment, and a link may also point to a file, a program or another app. Only those of the web and mail stay.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for (link, range) in result.runs[\.link] {
            if let link, !link.isWeb, link.scheme?.lowercased() != "mailto" { result[range].link = nil }
        }
        return result
    }

    private var styled: AttributedString {
        var result = AttributedString(), isCode = false
        for (index, line) in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").enumerated() {
            if index > 0 { result += AttributedString("\n") }
            if line.hasPrefix("```") {
                isCode.toggle()
            } else if isCode {
                var code = AttributedString(line)
                code.font = .body.monospaced()
                result += code
            } else if let heading = line.wholeMatch(of: /#{1,6} +(.+)/) {
                var title = Self.inline(String(heading.output.1))
                title.font = .headline
                result += title
            } else if let bullet = line.wholeMatch(of: /(\s*)[-*] +(.+)/) {
                result += AttributedString(bullet.output.1 + "• ") + Self.inline(String(bullet.output.2))
            } else {
                result += Self.inline(line)
            }
        }
        return result
    }

    var body: some View { Text(styled).textSelection(.enabled) }
}

private struct CreateIssueSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""
    @State private var isSending = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nueva issue").font(.title2.bold())
            Form {
                TextField("Título", text: $title)
                TextField("Descripción", text: $text, axis: .vertical).lineLimit(6...12)
            }
            if let failure { Text(failure).foregroundStyle(Theme.removed).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Publicar en \(store.forgeName)") {
                    isSending = true
                    Task {
                        if await store.createIssue(title: title, body: text) { dismiss() } else { failure = store.takeError() }
                        isSending = false
                    }
                }
                .mainButton()
                .disabled(title.isEmpty || isSending)
            }
        }
        .padding(20).frame(width: 520)
    }
}
