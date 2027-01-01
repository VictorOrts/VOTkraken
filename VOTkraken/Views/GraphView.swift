import SwiftUI

private enum Metrics {
    static let rowHeight: CGFloat = 32
    static let laneWidth: CGFloat = 22
    static let nodeSize: CGFloat = 20
    static let refsWidth: CGFloat = 200
    static let maxGraphWidth: CGFloat = 260
}

/// The columns that fit. The message goes first: the rest is also in the commit's details.
struct GraphColumns: Equatable {
    static let author: CGFloat = 130, date: CGFloat = 110, hash: CGFloat = 60
    private static let minimumMessage: CGFloat = 320

    var showsAuthor: Bool, showsDate: Bool, showsHash: Bool

    /// `room` is the width for the message and these columns.
    func fitting(_ room: CGFloat) -> GraphColumns {
        var result = self
        // The circle in the graph already says who wrote it.
        if room - result.width < Self.minimumMessage { result.showsAuthor = false }
        if room - result.width < Self.minimumMessage { result.showsHash = false }
        if room - result.width < Self.minimumMessage { result.showsDate = false }
        return result
    }

    private var width: CGFloat { (showsAuthor ? Self.author : 0) + (showsDate ? Self.date : 0) + (showsHash ? Self.hash : 0) }
}

struct GraphView: View {
    let store: RepositoryStore
    let search: String
    @Binding var scope: CommitSearchScope
    @AppStorage("graph.author") private var showsAuthor = true
    @AppStorage("graph.date") private var showsDate = true
    @AppStorage("graph.hash") private var showsHash = true
    @AppStorage("graph.onlyMatches") private var onlyMatches = false
    @FocusState private var isFocused: Bool
    @State private var width: CGFloat = 0

    private var chosenColumns: GraphColumns { GraphColumns(showsAuthor: showsAuthor, showsDate: showsDate, showsHash: showsHash) }

    private var columns: GraphColumns {
        width == 0 ? chosenColumns : chosenColumns.fitting(width - 38 - Metrics.refsWidth - max(graphWidth, 44))
    }

    private var graphWidth: CGFloat {
        min(CGFloat(store.graph.laneCount) * Metrics.laneWidth + 12, Metrics.maxGraphWidth)
    }

    private var visibleRows: [GraphRow] {
        guard onlyMatches, let matches = store.searchMatches else { return store.graph.rows }
        // Lines between commits that are no longer neighbours would lie.
        return store.graph.rows.filter { matches.contains($0.id) }
            .map { GraphRow(commit: $0.commit, lane: $0.lane, top: [], bottom: []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !search.isEmpty { searchBar }
            if store.multiSelection.count > 1 { selectionBar }
            header
            if store.graph.rows.isEmpty && store.hasLoaded {
                ContentUnavailableView("Sin commits", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text("Añade archivos y crea el primer commit."))
            } else {
                rows
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Picker("Buscar en", selection: $scope) {
                ForEach(CommitSearchScope.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
            Toggle("Solo coincidencias", isOn: $onlyMatches)
            Spacer()
            if let matches = store.searchMatches {
                let hidden = matches.count - store.searchResults.count
                Text(store.searchResults.isEmpty ? "Sin resultados" : "\(store.searchPosition + 1) de \(store.searchResults.count)")
                    .monospacedDigit().foregroundStyle(.secondary)
                if hidden > 0 {
                    Text("+\(hidden) sin cargar").foregroundStyle(Theme.warning)
                        .help("Hay coincidencias más antiguas. Usa «Cargar más commits» al final del grafo.")
                }
                Button("Anterior", systemImage: "chevron.up") { Task { await store.moveSearch(by: -1) } }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Siguiente", systemImage: "chevron.down") { Task { await store.moveSearch(by: 1) } }
                    .keyboardShortcut("g")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .labelStyle(.iconOnly).controlSize(.small)
        .padding(.horizontal, 10).frame(height: 32)
        .background(Theme.raised)
    }

    private var selectionBar: some View {
        let commits = store.selectedCommits
        let hasMerges = commits.contains { $0.parents.count > 1 }
        return HStack(spacing: 10) {
            Text("\(commits.count) commits seleccionados").bold()
            Spacer()
            Button("Comparar") { Task { await store.compareSelected() } }.disabled(commits.count != 2)
                .help("Diferencias entre los dos commits")
            Button("Cherry-pick") { Task { await store.cherryPickSelected() } }.disabled(hasMerges)
            Button("Revertir") { Task { await store.revertSelected() } }.disabled(hasMerges)
            Button("Copiar parche") { Task { await store.copyPatch(of: commits.map(\.hash).reversed()) } }.disabled(hasMerges)
            Button("Cancelar") { store.multiSelection = [] }
        }
        .disabled(store.isBusy)
        .controlSize(.small)
        .padding(.horizontal, 10).frame(height: 32)
        .background(Theme.accent.opacity(0.2))
    }

    private var header: some View {
        let columns = columns
        return HStack(spacing: 0) {
            Text("Rama / etiqueta").frame(width: Metrics.refsWidth, alignment: .leading)
            Text("Grafo").frame(width: max(graphWidth, 44), alignment: .leading)
            Text("Mensaje").frame(maxWidth: .infinity, alignment: .leading)
            if columns.showsAuthor { Text("Autor").frame(width: GraphColumns.author, alignment: .leading) }
            if columns.showsDate { Text("Fecha").frame(width: GraphColumns.date, alignment: .leading) }
            if columns.showsHash { Text("SHA").frame(width: GraphColumns.hash, alignment: .leading) }
            Menu {
                Toggle("Autor", isOn: $showsAuthor)
                Toggle("Fecha", isOn: $showsDate)
                Toggle("SHA", isOn: $showsHash)
                if columns != chosenColumns { Text("Algunas no caben: ensancha la ventana") }
                Divider()
                Toggle("Plegar todos los merges", isOn: Binding(
                    get: { store.folding.foldsAll }, set: { value in Task { await store.setFoldsAllMerges(value) } }))
            } label: { Label("Columnas y merges", systemImage: "gearshape").labelStyle(.iconOnly) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 18)
            .help("Columnas y merges")
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Theme.border.frame(height: 1) }
    }

    private var rows: some View {
        let columns = columns, visible = visibleRows
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { row in
                        CommitRow(
                            row: row, labels: store.labels[row.commit.hash] ?? [],
                            graphWidth: max(graphWidth, 44),
                            isSelected: store.multiSelection.isEmpty ? store.selection == RepositoryStore.selection(for: row.commit)
                                : store.multiSelection.contains(row.id),
                            isDimmed: !matches(row.commit),
                            wipFiles: row.commit.isWIP ? store.status.staged + store.status.unstaged : [],
                            hiddenCount: store.foldedCounts[row.id],
                            toggleFold: { Task { await store.toggleFold(row.id) } },
                            columns: columns
                        )
                        .gesture(TapGesture(count: 2).onEnded {
                            if !row.commit.isWIP { Task { await store.checkout(commit: row.commit.hash) } }
                        })
                        .simultaneousGesture(TapGesture().onEnded {
                            isFocused = true
                            let keys = NSEvent.modifierFlags
                            if !row.commit.isWIP, keys.contains(.command) {
                                store.toggleInSelection(row.id, keepingCurrent: true)
                                return
                            }
                            if !row.commit.isWIP, keys.contains(.shift) {
                                store.extendSelection(to: row.id)
                                return
                            }
                            Task { await store.select(RepositoryStore.selection(for: row.commit)) }
                        })
                        .accessibilityAction { Task { await store.select(RepositoryStore.selection(for: row.commit)) } }
                        .contextMenu { if !row.commit.isWIP { menu(for: row.commit) } }
                        .modifier(CommitDragging(store: store, commit: row.commit))
                    }
                    if store.canLoadMore {
                        if visible.count < store.graph.rows.count {
                            Button("Cargar más commits") { Task { await store.loadMore() } }.padding()
                        } else {
                            // A new identity after each page makes it load again if it is still on screen.
                            ProgressView().controlSize(.small).padding().id("more-\(store.graph.rows.count)")
                                .onAppear { Task { await store.loadMore() } }
                        }
                    }
                }
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                let skipsHidden = onlyMatches && store.searchMatches != nil
                switch direction {
                case .up where skipsHidden: Task { await store.moveSearch(by: -1) }
                case .down where skipsHidden: Task { await store.moveSearch(by: 1) }
                case .up: Task { await store.moveSelection(by: -1) }
                case .down: Task { await store.moveSelection(by: 1) }
                default: break
                }
            }
            .onChange(of: store.selection) { reveal(proxy) }
            // Opening a file shrinks the graph and could leave the selected commit out of sight.
            .onChange(of: store.selectedFile == nil) {
                Task { try? await Task.sleep(for: .milliseconds(50)); reveal(proxy) }
            }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) {
        switch store.selection {
        case .wip: proxy.scrollTo(Commit.wipHash)
        case .commit(let hash): proxy.scrollTo(hash)
        case nil: break
        }
    }

    private func matches(_ commit: Commit) -> Bool { store.searchMatches?.contains(commit.hash) ?? true }

    @ViewBuilder
    private func menu(for commit: Commit) -> some View {
        if commit.parents.count > 1 || store.foldedCounts[commit.hash] != nil {
            Button(store.folding.isFolded(commit.hash) ? "Desplegar merge" : "Plegar merge") { Task { await store.toggleFold(commit.hash) } }
            Divider()
        }
        Button("Checkout") { Task { await store.checkout(commit: commit.hash) } }
        Button("Nueva rama aquí…") { store.prompt = .branch(at: commit.hash) }
        Button("Nueva etiqueta aquí…") { store.prompt = .tag(at: commit.hash) }
        Divider()
        Button("Cherry-pick") { Task { await store.cherryPick(commit.hash) } }.disabled(commit.parents.count > 1)
        Button("Cherry-pick sin crear el commit") { Task { await store.cherryPickWithoutCommit(commit) } }
            .disabled(commit.parents.count > 1 || store.operation != nil)
        if commit.parents.count > 1 {
            // A stash looks like a merge, and has nothing to take out.
            Button("Revertir la fusión…") { store.confirmRevertMerge(commit) }.disabled(store.stashes.contains { $0.hash == commit.hash })
        } else {
            Button("Revertir") { Task { await store.revert(commit.hash) } }
        }
        if let branch = store.status.branch {
            Button("Añadir lo preparado a este commit") { Task { await store.addStaged(to: commit) } }
                .disabled(store.status.staged.isEmpty || store.status.hasConflicts || store.operation != nil || commit.parents.count > 1)
            Button("Rebase interactivo desde aquí…") { Task { await store.prepareInteractiveRebase(from: commit) } }
                .disabled(!store.status.isClean)
            Button("Partir en dos…") { Task { await store.prepareInteractiveRebase(from: commit, splitting: true) } }
                .disabled(!store.status.isClean || commit.parents.count > 1)
            Menu("Reset de \(branch) hasta aquí") {
                Button("Soft: conserva los cambios preparados") { Task { await store.reset(to: commit, mode: .soft) } }
                Button("Mixed: conserva los archivos") { Task { await store.reset(to: commit, mode: .mixed) } }
                Button("Hard: descarta todo…", role: .destructive) { Task { await store.reset(to: commit, mode: .hard) } }
            }
        }
        Button("Bisect: aquí funcionaba, ahora falla") { Task { await store.startBisect(good: commit.hash) } }
            .disabled(store.operation != nil || commit.hash == store.status.headHash)
        Divider()
        Button("Copiar SHA") { ExternalApp.copy(commit.hash) }
        Button("Copiar como parche") { Task { await store.copyPatch(of: [commit.hash]) } }.disabled(commit.parents.count > 1)
        Button("Guardar como parche…") {
            Task { await store.savePatch(of: [commit.hash], suggestedName: commit.shortHash) }
        }
        .disabled(commit.parents.count > 1)
        Button("Exportar como .zip…") { Task { await store.exportZip(of: commit.hash, named: commit.shortHash) } }
        if let web = store.webRemote { Link("Abrir en el navegador", destination: web.commit(commit.hash)) }
    }
}

/// Dropping a commit onto another one reorders or joins them.
private struct CommitDragging: ViewModifier {
    let store: RepositoryStore
    let commit: Commit
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        if commit.isWIP { content } else {
            content
                .draggable(CommitDrop.prefix + commit.hash) { Text(commit.subject).lineLimit(1).padding(6) }
                .dropDestination(for: String.self) { items, _ in
                    guard let hash = items.first?.dropping(prefix: CommitDrop.prefix), hash != commit.hash, !store.isBusy else { return false }
                    store.commitDrop = CommitDrop(source: hash, target: commit.hash)
                    return true
                } isTargeted: { isTargeted = $0 }
                .overlay { if isTargeted { Rectangle().stroke(Theme.accent, lineWidth: 2) } }
        }
    }
}

private struct CommitRow: View {
    let row: GraphRow
    let labels: [RefLabel]
    let graphWidth: CGFloat
    let isSelected: Bool
    let isDimmed: Bool
    let wipFiles: [FileChange]
    /// Commits inside this merge while it is folded.
    let hiddenCount: Int?
    let toggleFold: () -> Void
    let columns: GraphColumns

    @State private var isHovering = false

    private var color: Color { Theme.lane(row.lane) }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                let (shown, hidden) = RefLabel.split(labels)
                ForEach(shown) { label in
                    // A short branch such as main is always whole; the rest share what is left.
                    RefChip(label: label, color: color).fixedSize(horizontal: label == shown.first && label.name.count <= 8, vertical: false)
                        .padding(.leading, label == shown.first ? 0 : 4).layoutPriority(1)
                }
                if !hidden.isEmpty {
                    Text("+\(hidden.count)").font(.caption2.bold()).foregroundStyle(.secondary).fixedSize().padding(.leading, 4).layoutPriority(2)
                        .help(hidden.map(\.name).joined(separator: "\n"))
                }
                // Ties the label to its commit across the columns.
                if !labels.isEmpty { color.opacity(0.55).frame(height: 1.5) }
            }
            .frame(width: Metrics.refsWidth, alignment: .leading)

            GraphCell(row: row, isLabelled: !labels.isEmpty).frame(width: graphWidth, height: Metrics.rowHeight).clipped()

            if row.commit.isWIP {
                Text("Cambios sin commit").italic().foregroundStyle(.secondary).padding(.trailing, 10)
                ChangeSummary(files: wipFiles)
                Spacer()
            } else {
                if let hiddenCount {
                    Button("+\(hiddenCount)", action: toggleFold)
                        .buttonStyle(.plain).font(.caption.bold().monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Theme.raised, in: .capsule).padding(.trailing, 6)
                        .help("Mostrar los commits de este merge")
                        .accessibilityLabel("Mostrar \(hiddenCount) commits plegados")
                }
                Text(row.commit.subject).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 10).help(row.commit.subject)
                if columns.showsAuthor {
                    Text(row.commit.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.trailing, 8).frame(width: GraphColumns.author, alignment: .leading)
                }
                if columns.showsDate {
                    Text(ShortDate.text(row.commit.date))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                        .frame(width: GraphColumns.date, alignment: .leading)
                        .help(row.commit.date.formatted(date: .complete, time: .shortened))
                }
                if columns.showsHash {
                    Text(row.commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .frame(width: GraphColumns.hash, alignment: .leading)
                }
                Color.clear.frame(width: 18, height: 1) // Lines up with the column menu in the header.
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.rowHeight)
        .background(isSelected ? color.opacity(0.22) : isHovering ? Theme.ink.opacity(0.05) : .clear)
        .overlay(alignment: .leading) { if isSelected { color.frame(width: 3) } }
        .onHover { isHovering = $0 }
        .opacity(isDimmed ? 0.25 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct RefChip: View {
    let label: RefLabel
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            if label.isCurrent { Image(systemName: "checkmark") }
            Text(label.name).lineLimit(1).truncationMode(.middle)
            if label.isTag { Image(systemName: "tag.fill").foregroundStyle(Theme.yellow) }
            if label.isLocal { Image(systemName: "laptopcomputer") }
            if label.isRemote { Image(systemName: "cloud.fill").foregroundStyle(Theme.blue) }
        }
        .font(.caption.weight(label.isCurrent ? .bold : .medium))
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(color.opacity(label.isCurrent ? 0.5 : 0.2), in: .rect(cornerRadius: 5))
        .overlay { RoundedRectangle(cornerRadius: 5).stroke(color.opacity(label.isCurrent ? 0.9 : 0.45)) }
        .help(label.name)
    }
}

/// Draws the slice of the graph that belongs to one row.
private struct GraphCell: View {
    let row: GraphRow
    let isLabelled: Bool

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            if isLabelled {
                var link = Path()
                link.move(to: CGPoint(x: 0, y: middle))
                link.addLine(to: CGPoint(x: x(row.lane), y: middle))
                context.stroke(link, with: .color(Theme.lane(row.lane).opacity(0.55)), lineWidth: 1.5)
            }
            for edge in row.top { stroke(edge, from: 0, to: middle, in: context) }
            for edge in row.bottom { stroke(edge, from: middle, to: size.height, in: context) }

            let center = CGPoint(x: x(row.lane), y: middle)
            let radius = Metrics.nodeSize / 2
            let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                width: radius * 2, height: radius * 2))
            let color = Theme.lane(row.lane)
            if row.commit.isWIP {
                context.fill(circle, with: .color(Theme.background))
                context.stroke(circle, with: .color(color), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
            } else if row.commit.parents.count > 1 {
                context.fill(circle.applying(.init(translationX: -center.x, y: -center.y)
                    .concatenating(.init(scaleX: 0.5, y: 0.5))
                    .concatenating(.init(translationX: center.x, y: center.y))), with: .color(color))
            } else {
                // The person inside, the branch around.
                context.fill(circle, with: .color(Theme.person(row.commit.author)))
                context.stroke(circle, with: .color(color), lineWidth: 2)
                context.draw(Text(row.commit.author.initials).font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.white), at: center)
            }
        }
        .accessibilityHidden(true)
        .help(row.commit.author)
    }

    private func x(_ lane: Int) -> CGFloat { CGFloat(lane) * Metrics.laneWidth + Metrics.laneWidth / 2 }

    private func stroke(_ edge: GraphEdge, from top: CGFloat, to bottom: CGFloat, in context: GraphicsContext) {
        let start = CGPoint(x: x(edge.from), y: top), end = CGPoint(x: x(edge.to), y: bottom)
        var path = Path()
        path.move(to: start)
        if edge.from == edge.to {
            path.addLine(to: end)
        } else if top == 0 {
            // Joining the node: drop down, then turn towards it.
            path.addQuadCurve(to: end, control: CGPoint(x: start.x, y: end.y))
        } else {
            // Leaving the node: go sideways, then turn down.
            path.addQuadCurve(to: end, control: CGPoint(x: end.x, y: start.y))
        }
        context.stroke(path, with: .color(Theme.lane(edge.lane)),
                       style: StrokeStyle(lineWidth: 2, dash: edge.isWIP ? [3, 3] : []))
    }
}
