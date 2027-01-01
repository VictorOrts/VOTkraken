import SwiftUI

/// The selected file: its diff, history, blame or conflict editor.
struct FileView: View {
    let store: RepositoryStore
    let selection: FileSelection
    @AppStorage("diff.sideBySide") private var sideBySide = false
    @AppStorage("diff.showsImage") private var showsImage = true

    @AppStorage(PanelLayout.keepsGraphKey) private var keepsGraph = true
    @State private var isFinding = false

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
                    case .diff: DiffView(store: store, selection: selection, sideBySide: sideBySide && !isReview, isReview: isReview, showsImage: showsImage, isFinding: $isFinding)
                    case .history: HistoryView(store: store)
                    case .blame: BlameView(store: store, fileName: selection.file.fileName)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var optionsMenu: some View {
        Menu("Opciones", systemImage: "slider.horizontal.3") {
            Toggle("Ignorar espacios", isOn: Binding(
                get: { store.diffOptions.ignoresWhitespace },
                set: { value in change { $0.ignoresWhitespace = value } }
            ))
            Picker("Contexto", selection: Binding(
                get: { store.diffOptions.contextLines }, set: { value in change { $0.contextLines = value } }
            )) {
                ForEach([3, 10, 25], id: \.self) { Text("\($0) líneas de contexto").tag($0) }
                Text("Archivo completo").tag(DiffOptions.wholeFile)
            }
            .pickerStyle(.inline)
        }
        .menuIndicator(.hidden).labelStyle(.iconOnly).fixedSize().help("Espacios y contexto")
    }

    private func change(_ edit: (inout DiffOptions) -> Void) {
        var options = store.diffOptions
        edit(&options)
        Task { await store.setDiffOptions(options) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(selection.file.fileName).font(.headline).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Text(selection.file.directory).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .layoutPriority(1)
            .help(selection.file.path)
            if let diff = store.diff, !isConflicted, !diff.isBinary {
                if diff.additions > 0 { Text("+\(diff.additions)").foregroundStyle(Theme.added) }
                if diff.deletions > 0 { Text("−\(diff.deletions)").foregroundStyle(Theme.removed) }
            }
            Spacer()
            if !isConflicted {
                // SVG is both text and image.
                if store.fileMode == .diff, selection.file.path.lowercased().hasSuffix(".svg") {
                    Toggle("Ver como imagen", isOn: $showsImage).toggleStyle(.button)
                }
                if store.fileMode == .diff {
                    Toggle("Buscar", systemImage: "magnifyingglass", isOn: $isFinding)
                        .toggleStyle(.button).labelStyle(.iconOnly).keyboardShortcut("f").help("Buscar en el diff (⌘F)")
                    optionsMenu
                }
                Button("Comparar", systemImage: "arrow.left.arrow.right.square") { store.isComparing = true }
                    .labelStyle(.iconOnly).keyboardShortcut("d").help("Comparar el archivo entero con Tentáculo (⌘D)")
                if selection.file.kind != .untracked {
                    Button("Tinta", systemImage: "drop") { store.openInk(selection) }
                        .labelStyle(.iconOnly).keyboardShortcut("d", modifiers: [.command, .shift]).help("Tinta: ver cómo ha cambiado el archivo con el tiempo (⇧⌘D)")
                }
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
                        ForEach(FileMode.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if store.workspace == .graph {
                Button(keepsGraph ? "Ampliar" : "Mostrar el grafo",
                       systemImage: keepsGraph ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left") { keepsGraph.toggle() }
                    .labelStyle(.iconOnly).help(keepsGraph ? "Ocultar el grafo mientras ves archivos" : "Mostrar el grafo encima")
            }
            Button("Cerrar", systemImage: "xmark") { store.closeDiff() }
                .keyboardShortcut(.cancelAction)
                .labelStyle(.iconOnly)
                .help("Cerrar (Esc)")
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
    let showsImage: Bool
    @Binding var isFinding: Bool
    @State private var query = ""
    @State private var match = 0
    @State private var currentHunk = 0
    @State private var scrollTarget: DiffLine.ID?
    @State private var showsHuge = false
    @FocusState private var isQueryFocused: Bool
    @State private var commentingLine: DiffLine.ID?
    @State private var selectedLines: Set<DiffLine.ID> = []
    @State private var states: [DiffLine.ID: SyntaxHighlighter.State] = [:]

    /// Partial staging needs a plain modification; renames and untracked files are staged whole.
    private var stagingVerb: String? {
        // Without whitespace changes the fragment would not apply.
        guard selection.file.originalPath == nil, !store.diffOptions.ignoresWhitespace else { return nil }
        switch selection.source {
        case .unstaged where ![.untracked, .conflicted].contains(selection.file.kind): return tr("Preparar")
        case .staged: return tr("Quitar")
        default: return nil
        }
    }

    private var canSelectLines: Bool { stagingVerb != nil && selection.file.kind == .modified && !sideBySide }

    var body: some View {
        Group {
            if let diff = store.diff {
                if ImageDiffView.supports(selection.file.path), diff.isBinary || showsImage {
                    ImageDiffView(store: store, selection: selection)
                } else if diff.isBinary {
                    ContentUnavailableView("Archivo binario", systemImage: "doc.zipper")
                } else if diff.isTooLarge {
                    ContentUnavailableView("Diff demasiado grande", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Pasa de \(FileDiff.sizeLimit.formatted(.byteCount(style: .file))). Ábrelo con otra herramienta."))
                } else if diff.hunks.isEmpty {
                    ContentUnavailableView("Sin cambios de contenido", systemImage: "doc")
                } else if !showsHuge, diff.lineTotal > 20_000 {
                    ContentUnavailableView {
                        Label("Diff muy grande", systemImage: "doc.text.magnifyingglass")
                    } description: { Text("\(diff.lineTotal.formatted()) líneas.") } actions: {
                        Button("Mostrar igualmente") { showsHuge = true }
                    }
                } else {
                    hunks(diff)
                }
            } else {
                ProgressView()
            }
        }
        .task(id: store.diff) {
            guard let hunks = store.diff?.hunks, let highlighter = SyntaxHighlighter(fileName: selection.file.fileName) else { return states = [:] }
            let found = await Task.detached { highlighter.states(hunks) }.value
            if !Task.isCancelled { states = found }
        }
        // Line IDs belong to one diff; a reload invalidates them.
        .onChange(of: store.diff) { selectedLines = []; commentingLine = nil; match = 0; currentHunk = 0; scrollTarget = nil }
        .onChange(of: selection) { showsHuge = false }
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
            ForEach(threads(path: path, line: number, side: side)) { PublishedThread(store: store, first: $0) }
            if commentingLine == line.id {
                CommentEditor {
                    store.addComment($0, path: path, line: number, side: side, otherLine: line.kind == .context ? line.oldNumber : nil)
                    commentingLine = nil
                    return true
                } cancel: {
                    commentingLine = nil
                }
            }
        }
    }

    private func threads(path: String, line: Int, side: ReviewComment.Side) -> [PublishedComment] {
        (store.conversation?.lineComments ?? []).filter {
            $0.inReplyToId == nil && $0.path == path && $0.line == line && $0.side == side.rawValue
        }
    }

    private func findBar(_ matches: [DiffLine.ID]) -> some View {
        HStack {
            TextField("Buscar en el diff", text: $query).accessibilityLabel("Buscar en el diff").textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                .focused($isQueryFocused)
                .onSubmit { move(in: matches, by: 1) }
                .onChange(of: query) { match = 0 }
            Text(query.isEmpty ? "" : matches.isEmpty ? "Sin resultados" : "\(min(match, matches.count - 1) + 1) de \(matches.count)")
                .foregroundStyle(.secondary).monospacedDigit()
            Button("Anterior", systemImage: "chevron.up") { move(in: matches, by: -1) }.disabled(matches.isEmpty)
            Button("Siguiente", systemImage: "chevron.down") { move(in: matches, by: 1) }.disabled(matches.isEmpty)
            Spacer()
            Button("Cerrar búsqueda", systemImage: "xmark") { isFinding = false }
        }
        .labelStyle(.iconOnly).controlSize(.small)
        .padding(.horizontal, 12).frame(height: 34)
        .background(Theme.panel)
        .onAppear { isQueryFocused = true }
        .onDisappear { query = "" }
    }

    private func move(in matches: [DiffLine.ID], by offset: Int) {
        guard !matches.isEmpty else { return }
        // The first Return shows the first match.
        match = scrollTarget.map(matches.contains) == true ? (match + offset + matches.count) % matches.count : 0
        scrollTarget = matches[match]
    }

    private func jump(_ diff: FileDiff, by offset: Int) {
        currentHunk = min(max(currentHunk + offset, 0), diff.hunks.count - 1)
        scrollTarget = diff.hunks[currentHunk].lines.first?.id
    }

    private func hunks(_ diff: FileDiff) -> some View {
        let highlighter = SyntaxHighlighter(fileName: selection.file.fileName)
        let matches = query.isEmpty ? [] : diff.hunks.flatMap(\.lines).filter { $0.text.localizedCaseInsensitiveContains(query) }.map(\.id)
        return VStack(spacing: 0) {
            if isFinding { findBar(matches) }
            ScrollViewReader { proxy in
                ScrollView { lines(diff, highlighter) }
                    .onChange(of: scrollTarget) { _, target in
                        guard let target else { return }
                        proxy.scrollTo(sideBySide ? pairID(of: target, in: diff) : target, anchor: .center)
                    }
            }
            .overlay(alignment: .bottomTrailing) {
                if diff.hunks.count > 1 {
                    HStack {
                        Button("Cambio anterior", systemImage: "arrow.up") { jump(diff, by: -1) }.keyboardShortcut(.upArrow)
                        Button("Cambio siguiente", systemImage: "arrow.down") { jump(diff, by: 1) }.keyboardShortcut(.downArrow)
                    }
                    .labelStyle(.iconOnly).controlSize(.small)
                    .padding(6).background(Theme.raised, in: .capsule).padding(12)
                    .help("Ir de un cambio a otro (⌘↑ y ⌘↓)")
                }
            }
        }
    }

    /// Rows of the side-by-side view are identified by their first line.
    private func pairID(of line: DiffLine.ID, in diff: FileDiff) -> DiffLine.ID {
        for hunk in diff.hunks where hunk.lines.contains(where: { $0.id == line }) {
            return DiffPair.pairs(hunk.lines).first { $0.left?.id == line || $0.right?.id == line }?.id ?? line
        }
        return line
    }

    private func lines(_ diff: FileDiff, _ highlighter: SyntaxHighlighter?) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(diff.hunks) { hunk in
                Section {
                    if sideBySide {
                        ForEach(DiffPair.pairs(hunk.lines)) { SideBySideRow(pair: $0, highlighter: highlighter, states: states, query: query) }
                    } else {
                        ForEach(hunk.lines) { line in
                            DiffLineRow(line: line, highlighter: highlighter, state: states[line.id] ?? .code, query: query,
                                        isSelected: selectedLines.contains(line.id),
                                        hint: isReview ? tr("Comentar la línea") : tr("Seleccionar la línea"),
                                        toggle: action(for: line))
                            if isReview { comments(on: line) }
                        }
                    }
                } header: { header(hunk) }
            }
        }
    }

    private func toggle(_ line: DiffLine) {
        if selectedLines.remove(line.id) == nil { selectedLines.insert(line.id) }
    }

    /// The lines as they are in a commit: only there does git know their history.
    private func fragment(_ hunk: DiffHunk, chosen: Set<DiffLine.ID>) -> FragmentRequest? {
        let lines = hunk.lines.filter { chosen.isEmpty || chosen.contains($0.id) }
        let path = selection.file.path, oldPath = selection.file.originalPath ?? path
        let numbers: [Int], hash: String, file: String
        switch selection.source {
        case .commit(let commit), .range(_, let commit):
            (numbers, hash, file) = (lines.compactMap(\.newNumber), commit, path)
        case .files: return nil
        case .unstaged where store.status.staged.contains(where: { $0.path == path }): return nil
        case .staged, .unstaged:
            guard let head = store.status.headHash else { return nil }
            (numbers, hash, file) = (lines.compactMap(\.oldNumber), head, oldPath)
        }
        guard let first = numbers.min(), let last = numbers.max() else { return nil }
        return FragmentRequest(path: file, lines: first...last, hash: hash)
    }

    private func header(_ hunk: DiffHunk) -> some View {
        let chosen = selectedLines.intersection(hunk.lines.map(\.id))
        return HStack {
            Text(hunk.header).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if let request = fragment(hunk, chosen: chosen) {
                Button("Historial del fragmento", systemImage: "clock.arrow.circlepath") { store.fragment = request }
                    .labelStyle(.iconOnly).controlSize(.small).help("Historial de estas líneas")
            }
            if let stagingVerb {
                Group {
                    if selection.source == .unstaged, chosen.isEmpty {
                        Button("Descartar…", role: .destructive) { store.confirmDiscard(hunk) }
                    }
                    Button(chosen.isEmpty ? "\(stagingVerb) fragmento"
                           : "\(stagingVerb) \(chosen.count == 1 ? tr("1 línea") : tr("\(chosen.count) líneas"))") {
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
struct CodeText: View {
    let text: String
    let highlighter: SyntaxHighlighter?
    var state = SyntaxHighlighter.State.code
    var changes: [Range<Int>] = []
    var changeColor = Color.clear
    var changeStrength = 0.38
    var query = ""

    var styled: AttributedString {
        guard !text.isEmpty else { return " " }
        // Minified files have lines of megabytes; laying them out would freeze the window.
        guard text.utf8.count < 5000 else { return AttributedString(text.prefix(2000) + tr(" … línea recortada")) }
        var result = highlighter?.highlight(text, from: state) ?? AttributedString(text)
        for range in changes {
            let characters = result.characters
            guard let start = characters.index(characters.startIndex, offsetBy: range.lowerBound, limitedBy: characters.endIndex),
                  let end = characters.index(start, offsetBy: range.count, limitedBy: characters.endIndex) else { continue }
            result[start..<end].backgroundColor = changeColor.opacity(changeStrength)
        }
        if !query.isEmpty {
            var start = result.startIndex
            while start < result.endIndex, let found = result[start...].range(of: query, options: .caseInsensitive) {
                result[found].backgroundColor = Theme.warning.opacity(0.55)
                start = found.upperBound
            }
        }
        return result
    }

    var body: some View {
        Text(styled)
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

struct DiffLineRow: View {
    let line: DiffLine
    let highlighter: SyntaxHighlighter?
    var state = SyntaxHighlighter.State.code
    let query: String
    let isSelected: Bool
    let hint: String
    /// Present when the line can be staged on its own or commented.
    let toggle: (() -> Void)?

    private var numberLabel: String {
        let number = line.newNumber ?? line.oldNumber ?? 0
        return switch line.kind {
        case .added: tr("Línea \(number), añadida")
        case .removed: tr("Línea \(number), eliminada")
        case .context: tr("Línea \(number)")
        case .note: tr("Nota")
        }
    }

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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(numberLabel)
            .accessibilityAddTraits(toggle == nil ? [] : isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { toggle?() }
            CodeText(text: line.text, highlighter: line.kind == .note ? nil : highlighter, state: state,
                     changes: line.changes, changeColor: line.color, query: query)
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
    let states: [DiffLine.ID: SyntaxHighlighter.State]
    let query: String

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
            CodeText(text: line?.text ?? "", highlighter: highlighter, state: line.flatMap { states[$0.id] } ?? .code,
                     changes: line?.changes ?? [], changeColor: line?.color ?? .clear, query: query)
        }
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(line.map { $0.color.opacity(0.13) } ?? Theme.ink.opacity(0.03))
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
    @State private var states: [Int: SyntaxHighlighter.State] = [:]

    var body: some View {
        if let lines = store.blame {
            let highlighter = SyntaxHighlighter(fileName: fileName)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(lines) { line in
                        // Name the commit only where a block starts.
                        let startsBlock = line.number == 1 || !lines.indices.contains(line.number - 2) || lines[line.number - 2].hash != line.hash
                        HStack(alignment: .top, spacing: 8) {
                            Button { Task { await store.showInGraph(line.hash) } } label: {
                                HStack {
                                    Text(line.isUncommitted ? tr("Sin commit") : line.author).lineLimit(1)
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
                            CodeText(text: line.text, highlighter: highlighter, state: states[line.number] ?? .code)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 1).padding(.leading, 12)
                        .overlay(alignment: .top) { if startsBlock { Theme.border.frame(height: 1) } }
                    }
                }
            }
            .task(id: lines.map(\.text).hashValue) {
                let texts = lines.map { (id: $0.number, text: $0.text) }
                states = await Task.detached { highlighter?.states(texts) ?? [:] }.value
            }
        } else {
            ProgressView()
        }
    }
}
