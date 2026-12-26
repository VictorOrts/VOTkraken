import SwiftUI

private enum Metrics {
    static let rowHeight: CGFloat = 32
    static let laneWidth: CGFloat = 22
    static let nodeSize: CGFloat = 20
    static let refsWidth: CGFloat = 170
    static let maxGraphWidth: CGFloat = 260
}

struct GraphView: View {
    let store: RepositoryStore
    let search: String
    @FocusState private var isFocused: Bool

    private var graphWidth: CGFloat {
        min(CGFloat(store.graph.laneCount) * Metrics.laneWidth + 12, Metrics.maxGraphWidth)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.graph.rows.isEmpty && store.hasLoaded {
                ContentUnavailableView("Sin commits", systemImage: "point.3.connected.trianglepath.dotted",
                                       description: Text("Añade archivos y crea el primer commit."))
            } else {
                rows
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Rama / etiqueta").frame(width: Metrics.refsWidth, alignment: .leading)
            Text("Grafo").frame(width: max(graphWidth, 44), alignment: .leading)
            Text("Mensaje").frame(maxWidth: .infinity, alignment: .leading)
            Text("Fecha").frame(width: 130, alignment: .leading)
            Text("SHA").frame(width: 60, alignment: .leading)
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Theme.panel)
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.graph.rows) { row in
                        CommitRow(
                            row: row, labels: store.labels[row.commit.hash] ?? [],
                            graphWidth: max(graphWidth, 44),
                            isSelected: store.selection == RepositoryStore.selection(for: row.commit),
                            isDimmed: !matches(row.commit),
                            wipCount: store.status.changedFileCount
                        )
                        .gesture(TapGesture(count: 2).onEnded {
                            if !row.commit.isWIP { Task { await store.checkout(commit: row.commit.hash) } }
                        })
                        .simultaneousGesture(TapGesture().onEnded {
                            isFocused = true
                            Task { await store.select(RepositoryStore.selection(for: row.commit)) }
                        })
                        .contextMenu { if !row.commit.isWIP { menu(for: row.commit) } }
                    }
                    if store.canLoadMore {
                        Button("Cargar más commits") { Task { await store.loadMore() } }.padding()
                    }
                }
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .up: Task { await store.moveSelection(by: -1) }
                case .down: Task { await store.moveSelection(by: 1) }
                default: break
                }
            }
            .onChange(of: store.selection) { _, selection in
                switch selection {
                case .wip: proxy.scrollTo(Commit.wipHash)
                case .commit(let hash): proxy.scrollTo(hash)
                case nil: break
                }
            }
            .onChange(of: search) {
                if !search.isEmpty, let match = store.graph.rows.first(where: { matches($0.commit) }) {
                    proxy.scrollTo(match.id, anchor: .center)
                }
            }
        }
    }

    private func matches(_ commit: Commit) -> Bool {
        search.isEmpty || commit.subject.localizedStandardContains(search)
            || commit.author.localizedStandardContains(search) || commit.hash.hasPrefix(search.lowercased())
    }

    @ViewBuilder
    private func menu(for commit: Commit) -> some View {
        Button("Checkout") { Task { await store.checkout(commit: commit.hash) } }
        Button("Nueva rama aquí…") { store.prompt = .branch(at: commit.hash) }
        Button("Nueva etiqueta aquí…") { store.prompt = .tag(at: commit.hash) }
        Divider()
        Button("Cherry-pick") { Task { await store.cherryPick(commit.hash) } }.disabled(commit.parents.count > 1)
        Button("Revertir") { Task { await store.revert(commit.hash) } }.disabled(commit.parents.count > 1)
        if let branch = store.status.branch {
            Button("Rebase interactivo desde aquí…") { Task { await store.prepareInteractiveRebase(from: commit) } }
                .disabled(!store.status.isClean)
            Menu("Reset de \(branch) hasta aquí") {
                Button("Soft: conserva los cambios preparados") { Task { await store.reset(to: commit, mode: .soft) } }
                Button("Mixed: conserva los archivos") { Task { await store.reset(to: commit, mode: .mixed) } }
                Button("Hard: descarta todo…", role: .destructive) { Task { await store.reset(to: commit, mode: .hard) } }
            }
        }
        Divider()
        Button("Copiar SHA") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commit.hash, forType: .string)
        }
    }
}

private struct CommitRow: View {
    let row: GraphRow
    let labels: [RefLabel]
    let graphWidth: CGFloat
    let isSelected: Bool
    let isDimmed: Bool
    let wipCount: Int

    private var color: Color { Theme.lane(row.lane) }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let first = labels.first { RefChip(label: first, color: color) }
                if labels.count > 1 {
                    Text("+\(labels.count - 1)").font(.caption2).foregroundStyle(.secondary)
                        .help(labels.dropFirst().map(\.name).joined(separator: "\n"))
                }
            }
            .padding(.trailing, 6)
            .frame(width: Metrics.refsWidth, alignment: .leading)

            GraphCell(row: row).frame(width: graphWidth, height: Metrics.rowHeight).clipped()

            if row.commit.isWIP {
                Text("// WIP").italic()
                Text(fileCount(wipCount)).font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
                Spacer()
            } else {
                Text(row.commit.subject).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 10)
                Text(row.commit.date, format: .dateTime.day().month().year().hour().minute())
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: 130, alignment: .leading)
                Text(row.commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Metrics.rowHeight)
        .background(isSelected ? color.opacity(0.22) : .clear)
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
            if label.isTag { Image(systemName: "tag") }
            if label.isLocal { Image(systemName: "laptopcomputer") }
            if label.isRemote { Image(systemName: "cloud") }
        }
        .font(.caption.weight(label.isCurrent ? .bold : .medium))
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(color.opacity(label.isCurrent ? 0.55 : 0.28), in: .rect(cornerRadius: 4))
        .help(label.name)
    }
}

/// Draws the slice of the graph that belongs to one row.
private struct GraphCell: View {
    let row: GraphRow

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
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
                context.fill(circle, with: .color(color))
                context.draw(Text(row.commit.author.initials).font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black.opacity(0.75)), at: center)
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
