import SwiftUI

/// «Tinta»: the whole life of a file, moved with a timeline. Each line has the colour of who wrote it, or of when.
struct InkView: View {
    private enum Tint: String { case author, age }

    let store: RepositoryStore
    let target: InkTarget
    @AppStorage("ink.tint") private var tint = Tint.author
    @State private var moments: [InkMoment]?
    @State private var index = 0
    /// Read once each; only the ones near the current moment are kept.
    @State private var read: [Int: [BlameLine]] = [:]
    @State private var shown: InkVersion?
    @State private var chosen: BlameLine?
    @State private var isPlaying = false
    @State private var failure: String?
    @State private var states = Memo<[BlameLine], [Int: SyntaxHighlighter.State]>()

    private var fileName: String { (target.path as NSString).lastPathComponent }
    private var moment: InkMoment? { moments.flatMap { $0.indices.contains(index) ? $0[index] : nil } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.border.frame(height: 1)
            if let moments, !moments.isEmpty {
                Group {
                    if moment?.isDeleted == true {
                        ContentUnavailableView("Aquí se eliminó el archivo", systemImage: "trash")
                    } else if let failure {
                        ContentUnavailableView("No se puede leer esta versión", systemImage: "exclamationmark.triangle", description: Text(failure))
                    } else if let shown {
                        code(shown)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let chosen { origin(chosen) }
                Theme.border.frame(height: 1)
                timeline(moments)
            } else if moments != nil {
                ContentUnavailableView("Todavía no tiene historia", systemImage: "drop", description: Text(failure ?? tr("Aparecerá cuando el archivo esté en un commit.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.background)
        .task(id: target) { await load() }
        .task(id: index) { await show() }
        .task(id: isPlaying) { await play() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tinta")
    }

    // MARK: Reading

    private func load() async {
        do {
            let found = try await store.client.inkMoments(of: target)
            index = max(found.count - 1, 0)
            moments = found
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
            moments = []
        }
        await show()
    }

    private func lines(at position: Int) async throws -> [BlameLine]? {
        guard let moments, moments.indices.contains(position) else { return nil }
        if let known = read[position] { return known }
        let found = try await store.client.inkLines(moments[position])
        try Task.checkCancellation()
        read[position] = found
        if read.count > 80 { read = read.filter { abs($0.key - index) <= 30 } }
        return found
    }

    /// The version before stays on screen until this one is ready, so moving the timeline never blinks.
    private func show() async {
        guard moments?.isEmpty == false else { return }
        let position = index
        do {
            // While dragging, most of them are only passed by.
            if read[position] == nil { try await Task.sleep(for: .milliseconds(30)) }
            async let now = lines(at: position)
            async let before = lines(at: position - 1)
            let (current, previous) = try await (now, before)
            guard position == index, let current else { return }
            failure = nil
            chosen = nil
            shown = InkVersion(current, previous: previous)
            _ = try await lines(at: position + 1)
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled, position == index { failure = error.localizedDescription }
        }
    }

    private func play() async {
        guard isPlaying, let moments else { return }
        if index == moments.count - 1 { index = 0 }
        while index < moments.count - 1 {
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            index += 1
        }
        isPlaying = false
    }

    // MARK: Colours

    /// From blue, the oldest, to orange, the newest.
    private func color(_ line: BlameLine) -> Color {
        if line.isUncommitted { return Theme.added }
        switch tint {
        case .author: return Theme.person(line.author)
        case .age:
            guard let first = moments?.first?.commit?.date, let last = moments?.last(where: { $0.commit != nil })?.commit?.date, last > first else { return Theme.orange }
            return Theme.blue.mix(with: Theme.orange, by: min(max(line.date.timeIntervalSince(first) / last.timeIntervalSince(first), 0), 1))
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 10) {
            Label("Tinta", systemImage: "drop.fill").font(.headline).foregroundStyle(Theme.violet).fixedSize()
            Theme.border.frame(width: 1, height: 18)
            Text(verbatim: fileName).font(.headline).lineLimit(1).help(moment?.path ?? target.path)
            if let moment, moment.path != target.path { Text("Entonces se llamaba \(moment.path)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            Spacer()
            legend
            Picker("Color", selection: $tint) {
                Text("Autor").tag(Tint.author)
                Text("Antigüedad").tag(Tint.age)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().help("Qué dice el color de cada línea")
            Button("Cerrar Tinta", systemImage: "xmark") { store.ink = nil }
                .keyboardShortcut(.cancelAction).labelStyle(.iconOnly).help("Volver (Esc)")
        }
        .padding(.horizontal, 12).frame(height: 44).background(Theme.panel)
    }

    @ViewBuilder
    private var legend: some View {
        switch tint {
        case .age:
            HStack(spacing: 6) {
                Text("Antes")
                LinearGradient(colors: [Theme.blue, Theme.orange], startPoint: .leading, endPoint: .trailing).frame(width: 90, height: 8).clipShape(.capsule)
                Text("Ahora")
            }
            .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
        case .author:
            let counts = Dictionary(grouping: (shown?.lines ?? []).filter { !$0.isUncommitted }, by: \.author).mapValues(\.count).sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            HStack(spacing: 10) {
                ForEach(counts.prefix(3), id: \.key) { author, count in
                    HStack(spacing: 5) {
                        Circle().fill(Theme.person(author)).frame(width: 8, height: 8)
                        Text(verbatim: "\(author) · \(count)").lineLimit(1)
                    }
                    .help("Líneas suyas en esta versión")
                }
                if counts.count > 3 { Text("y \(counts.count - 3) más") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func code(_ version: InkVersion) -> some View {
        let highlighter = SyntaxHighlighter(fileName: fileName)
        let states = states(version.lines) { highlighter?.states(version.lines.map { ($0.number, $0.text) }) ?? [:] }
        return GeometryReader { space in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(version.lines) { line in
                        row(line, isFresh: version.fresh.contains(line.number), highlighter, states[line.number] ?? .code)
                            .frame(width: max(Double(version.columns) * 7.3 + 110, space.size.width), alignment: .leading)
                            .background(color(line).opacity(chosen == line ? 0.45 : version.fresh.contains(line.number) ? 0.3 : 0.1))
                            .contentShape(.rect)
                            .onTapGesture { chosen = chosen == line ? nil : line }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(tr("Línea \(line.number): \(line.text)"))
                            .accessibilityValue(version.fresh.contains(line.number) ? tr("nueva, de \(line.author)") : line.author)
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .frame(minHeight: space.size.height, alignment: .top)
            }
            .defaultScrollAnchor(.topLeading)
        }
    }

    private func row(_ line: BlameLine, isFresh: Bool, _ highlighter: SyntaxHighlighter?, _ state: SyntaxHighlighter.State) -> some View {
        HStack(spacing: 0) {
            color(line).frame(width: isFresh ? 6 : 3).frame(width: 6, alignment: .leading)
            Text(verbatim: "\(line.number)").foregroundStyle(.tertiary).frame(width: 46, alignment: .trailing)
            Text(verbatim: isFresh ? "+" : "").bold().foregroundStyle(color(line)).frame(width: 20)
            Text(CodeText(text: line.text, highlighter: highlighter, state: state).styled).lineLimit(1).fixedSize()
        }
        .font(.system(size: 12, design: .monospaced)).frame(height: ComparisonLayout.lineHeight)
    }

    /// Where the chosen line comes from.
    private func origin(_ line: BlameLine) -> some View {
        HStack(spacing: 10) {
            if line.isUncommitted {
                Label("Línea \(line.number): todavía sin commit", systemImage: "pencil")
            } else {
                Avatar(name: line.author, size: 22)
                Text(verbatim: line.summary).lineLimit(1)
                Text(verbatim: "\(line.author) · \(ShortDate.text(line.date))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let born = moments?.firstIndex(where: { $0.commit?.hash == line.hash }), born != index {
                    Button("Ir a cuando se escribió") { index = born }
                }
                Button("Ver commit") {
                    store.ink = nil
                    Task { await store.showInGraph(line.hash) }
                }
            }
            if line.isUncommitted { Spacer() }
        }
        .controlSize(.small).padding(.horizontal, 12).frame(height: 36).background(Theme.raised)
    }

    // MARK: Timeline

    private func timeline(_ moments: [InkMoment]) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button("Versión anterior", systemImage: "chevron.left") { move(-1) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0).help("Versión anterior (←)")
                Button(isPlaying ? "Pausar" : "Reproducir", systemImage: isPlaying ? "pause.fill" : "play.fill") { isPlaying.toggle() }
                    .keyboardShortcut(.space, modifiers: []).disabled(moments.count < 2).help("Ver cómo cambia (espacio)")
                Button("Versión siguiente", systemImage: "chevron.right") { move(1) }.keyboardShortcut(.rightArrow, modifiers: []).disabled(index == moments.count - 1).help("Versión siguiente (→)")
                if let moment {
                    if let commit = moment.commit {
                        Avatar(name: commit.author, size: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: commit.subject).bold().lineLimit(1)
                            Text(verbatim: "\(commit.author) · \(ShortDate.text(commit.date)) · \(commit.shortHash)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    } else {
                        Label("Sin commit todavía", systemImage: "pencil").labelStyle(.titleAndIcon).bold().foregroundStyle(Theme.added)
                    }
                }
                Spacer()
                if let fresh = shown?.fresh.count, fresh > 0 { Text(fresh == 1 ? tr("1 línea nueva") : tr("\(fresh) líneas nuevas")).font(.caption).foregroundStyle(Theme.added) }
                Text("Versión \(index + 1) de \(moments.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            .labelStyle(.iconOnly).frame(height: 32)
            track(moments).frame(height: 30)
        }
        .padding(.horizontal, 14).padding(.vertical, 8).background(Theme.panel)
    }

    private func move(_ step: Int) {
        isPlaying = false
        index = min(max(index + step, 0), (moments?.count ?? 1) - 1)
    }

    private func track(_ moments: [InkMoment]) -> some View {
        GeometryReader { space in
            let inset = 9.0, step = moments.count > 1 ? (space.size.width - inset * 2) / Double(moments.count - 1) : 0
            Canvas { context, size in
                let middle = size.height / 2
                context.fill(Path(roundedRect: CGRect(x: inset, y: middle - 2, width: size.width - inset * 2, height: 4), cornerRadius: 2), with: .color(Theme.raised))
                context.fill(Path(roundedRect: CGRect(x: inset, y: middle - 2, width: step * Double(index), height: 4), cornerRadius: 2), with: .color(Theme.violet))
                let radius = min(max(step / 3, 1.5), 5)
                for (position, moment) in moments.enumerated() {
                    let color = moment.commit.map { Theme.person($0.author) } ?? Theme.added, x = inset + step * Double(position)
                    context.fill(Path(ellipseIn: CGRect(x: x - radius, y: middle - radius, width: radius * 2, height: radius * 2)), with: .color(color))
                }
                let head = CGRect(x: inset + step * Double(index) - 8, y: middle - 8, width: 16, height: 16)
                context.fill(Path(ellipseIn: head), with: .color(Theme.violet))
                context.stroke(Path(ellipseIn: head.insetBy(dx: 1, dy: 1)), with: .color(.white), lineWidth: 2)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard step > 0 else { return }
                isPlaying = false
                let position = min(max(Int(((drag.location.x - inset) / step).rounded()), 0), moments.count - 1)
                if position != index { index = position }
            })
        }
        .accessibilityElement()
        .accessibilityLabel("Línea del tiempo")
        .accessibilityValue(tr("Versión \(index + 1) de \(moments.count)"))
        .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
    }
}
