import SwiftUI

/// The selected file: its diff, history, blame or conflict editor.
struct FileView: View {
    let store: RepositoryStore
    let selection: FileSelection
    @AppStorage("diff.sideBySide") private var sideBySide = false

    private var isReview: Bool { if case .range = selection.source { true } else { false } }
    private var isConflicted: Bool { selection.file.kind == .conflicted }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isConflicted {
                ConflictView(store: store, file: selection.file)
            } else {
                Group {
                    switch store.fileMode {
                    case .diff: DiffView(store: store, selection: selection, sideBySide: sideBySide && !isReview, isReview: isReview)
                    case .history: HistoryView(store: store)
                    case .blame: BlameView(store: store, fileName: selection.file.fileName)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(selection.file.path).font(.headline).lineLimit(1).truncationMode(.head)
            if let diff = store.diff, !isConflicted {
                Text("+\(diff.additions)").foregroundStyle(Theme.added)
                Text("−\(diff.deletions)").foregroundStyle(Theme.removed)
            }
            Spacer()
            if !isConflicted {
                if store.fileMode == .diff, !isReview {
                    Toggle("Lado a lado", systemImage: "rectangle.split.2x1", isOn: $sideBySide)
                        .toggleStyle(.button)
                        .labelStyle(.iconOnly)
                        .help("Mostrar lado a lado")
                }
                if selection.file.kind != .untracked {
                    Picker("Vista", selection: Binding(
                        get: { store.fileMode }, set: { mode in Task { await store.setFileMode(mode) } }
                    )) {
                        ForEach(FileMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Button("Cerrar", systemImage: "xmark") { store.closeDiff() }
                .keyboardShortcut(.cancelAction)
                .labelStyle(.iconOnly)
                .help("Volver al grafo (Esc)")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Theme.panel)
    }
}

private struct DiffView: View {
    let store: RepositoryStore
    let selection: FileSelection
    let sideBySide: Bool
    let isReview: Bool
    @State private var commentingLine: DiffLine.ID?
    @State private var selectedLines: Set<DiffLine.ID> = []

    /// Partial staging needs a plain modification; renames and untracked files are staged whole.
    private var stagingVerb: String? {
        guard selection.file.originalPath == nil else { return nil }
        switch selection.source {
        case .unstaged where ![.untracked, .conflicted].contains(selection.file.kind): return "Preparar"
        case .staged: return "Quitar"
        default: return nil
        }
    }

    private var canSelectLines: Bool { stagingVerb != nil && selection.file.kind == .modified && !sideBySide }

    var body: some View {
        Group {
            if let diff = store.diff {
                if diff.isBinary {
                    ContentUnavailableView("Archivo binario", systemImage: "doc.zipper")
                } else if diff.hunks.isEmpty {
                    ContentUnavailableView("Sin cambios de contenido", systemImage: "doc")
                } else {
                    hunks(diff)
                }
            } else {
                ProgressView()
            }
        }
        // Line IDs belong to one diff; a reload invalidates them.
        .onChange(of: store.diff) { selectedLines = []; commentingLine = nil }
    }

    private func action(for line: DiffLine) -> (() -> Void)? {
        if isReview, line.kind != .note { return { commentingLine = line.id } }
        return canSelectLines && line.isChange ? { toggle(line) } : nil
    }

    @ViewBuilder
    private func comments(on line: DiffLine) -> some View {
        let side: ReviewComment.Side = line.kind == .removed ? .LEFT : .RIGHT
        let path = selection.file.path
        if let number = side == .LEFT ? line.oldNumber : line.newNumber {
            ForEach(store.draft.comments.filter { $0.path == path && $0.side == side && $0.line == number }) { comment in
                CommentBubble(comment: comment) { store.deleteComment(comment.id) }
            }
            if commentingLine == line.id {
                CommentEditor {
                    store.addComment($0, path: path, line: number, side: side)
                    commentingLine = nil
                } cancel: {
                    commentingLine = nil
                }
            }
        }
    }

    private func hunks(_ diff: FileDiff) -> some View {
        let highlighter = SyntaxHighlighter(fileName: selection.file.fileName)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(diff.hunks) { hunk in
                    Section {
                        if sideBySide {
                            ForEach(DiffPair.pairs(hunk.lines)) { SideBySideRow(pair: $0, highlighter: highlighter) }
                        } else {
                            ForEach(hunk.lines) { line in
                                DiffLineRow(line: line, highlighter: highlighter,
                                            isSelected: selectedLines.contains(line.id),
                                            hint: isReview ? "Comentar la línea" : "Seleccionar la línea",
                                            toggle: action(for: line))
                                if isReview { comments(on: line) }
                            }
                        }
                    } header: { header(hunk) }
                }
            }
        }
    }

    private func toggle(_ line: DiffLine) {
        if selectedLines.remove(line.id) == nil { selectedLines.insert(line.id) }
    }

    private func header(_ hunk: DiffHunk) -> some View {
        let chosen = selectedLines.intersection(hunk.lines.map(\.id))
        return HStack {
            Text(hunk.header).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if let stagingVerb {
                Group {
                    if selection.source == .unstaged, chosen.isEmpty {
                        Button("Descartar…", role: .destructive) { store.confirmDiscard(hunk) }
                    }
                    Button(chosen.isEmpty ? "\(stagingVerb) fragmento"
                           : "\(stagingVerb) \(chosen.count == 1 ? "1 línea" : "\(chosen.count) líneas")") {
                        Task { await store.toggleStaging(of: hunk, lines: chosen) }
                    }
                }
                .controlSize(.small)
                .disabled(store.isBusy)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Theme.raised)
    }
}

private extension DiffLine {
    var isChange: Bool { kind == .added || kind == .removed }

    var color: Color {
        switch kind {
        case .added: Theme.added
        case .removed: Theme.removed
        case .context, .note: .clear
        }
    }

    var marker: String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context, .note: " "
        }
    }
}

/// Line text with syntax colours; never empty, so blank lines keep their height.
private struct CodeText: View {
    let text: String
    let highlighter: SyntaxHighlighter?

    var body: some View {
        Text(text.isEmpty ? " " : highlighter?.highlight(text) ?? AttributedString(text))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LineNumber: View {
    let value: Int?
    var body: some View {
        Text(value.map(String.init) ?? "").foregroundStyle(.tertiary).frame(width: 46, alignment: .trailing)
    }
}

private struct DiffLineRow: View {
    let line: DiffLine
    let highlighter: SyntaxHighlighter?
    let isSelected: Bool
    let hint: String
    /// Present when the line can be staged on its own or commented.
    let toggle: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            HStack(spacing: 0) {
                LineNumber(value: line.oldNumber)
                LineNumber(value: line.newNumber)
                Text(isSelected ? "✓" : line.marker).foregroundStyle(line.color).frame(width: 20)
            }
            .contentShape(.rect)
            .onTapGesture { toggle?() }
            .help(toggle == nil ? "" : hint)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(toggle == nil ? [] : isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { toggle?() }
            CodeText(text: line.text, highlighter: line.kind == .note ? nil : highlighter)
                .foregroundStyle(line.kind == .note ? .secondary : .primary)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 1)
        .background(line.color.opacity(isSelected ? 0.35 : 0.13))
    }
}

private struct SideBySideRow: View {
    let pair: DiffPair
    let highlighter: SyntaxHighlighter?

    var body: some View {
        HStack(alignment: .top, spacing: 1) {
            cell(pair.left, number: pair.left?.oldNumber)
            cell(pair.right, number: pair.right?.newNumber)
        }
        .font(.system(size: 12, design: .monospaced))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func cell(_ line: DiffLine?, number: Int?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            LineNumber(value: number)
            CodeText(text: line?.text ?? "", highlighter: highlighter)
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(line.map { $0.color.opacity(0.13) } ?? Color.white.opacity(0.03))
    }
}

private struct HistoryView: View {
    let store: RepositoryStore

    var body: some View {
        if let history = store.history {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(history) { entry in
                        Button { Task { await store.open(entry) } } label: {
                            HStack(spacing: 10) {
                                Image(systemName: entry.file.kind.symbol).foregroundStyle(entry.file.kind.color)
                                    .frame(width: 16).accessibilityLabel(entry.file.kind.label)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.commit.subject).lineLimit(1)
                                    Text("\(entry.commit.author) · \(entry.commit.date.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let old = entry.file.originalPath {
                                        Text("Antes: \(old)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text(entry.commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .overlay { if history.isEmpty { ContentUnavailableView("Sin historial", systemImage: "clock") } }
        } else {
            ProgressView()
        }
    }
}

private struct BlameView: View {
    let store: RepositoryStore
    let fileName: String

    var body: some View {
        if let lines = store.blame {
            let highlighter = SyntaxHighlighter(fileName: fileName)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        // Name the commit only where a block starts.
                        let startsBlock = line.number == 1 || lines[line.number - 2].hash != line.hash
                        HStack(alignment: .top, spacing: 8) {
                            Button { Task { await store.showInGraph(line.hash) } } label: {
                                HStack {
                                    Text(line.isUncommitted ? "Sin commit" : line.author).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if !line.isUncommitted { Text(line.date, format: .dateTime.day().month().year(.twoDigits)) }
                                }
                                .opacity(startsBlock ? 1 : 0)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 190)
                            .disabled(line.isUncommitted)
                            .help(line.summary)
                            LineNumber(value: line.number)
                            CodeText(text: line.text, highlighter: highlighter)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 1).padding(.leading, 12)
                        .overlay(alignment: .top) { if startsBlock { Theme.border.frame(height: 1) } }
                    }
                }
            }
        } else {
            ProgressView()
        }
    }
}
