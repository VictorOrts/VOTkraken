import SwiftUI

/// Two trees side by side; each file opens in the comparator.
struct FoldersView: View {
    let store: RepositoryStore
    let comparison: FolderComparison
    @State private var hidden: Set<ChangeKind> = []
    @State private var showsEqual = false
    @State private var closed: Set<String> = []
    @State private var filter = ""

    private struct Node {
        var hasLeft = false, hasRight = false, changes = 0
    }

    private var shown: [FolderComparison.Entry] {
        comparison.entries.filter { entry in
            (FolderComparison.group(entry.kind).map { !hidden.contains($0) } ?? showsEqual)
                && (filter.isEmpty || entry.path.localizedCaseInsensitiveContains(filter) || entry.originalPath?.localizedCaseInsensitiveContains(filter) == true)
        }
    }

    var body: some View {
        let entries = shown, byPath = Dictionary(uniqueKeysWithValues: entries.map { ($0.path, $0) })
        let rows = FileListRow.tree(entries.map(\.path), closed: closed), folders = nodes(entries)
        VStack(spacing: 0) {
            header
            Theme.border.frame(height: 1)
            HStack(spacing: 0) {
                name(comparison.names.left)
                Color.clear.frame(width: 64)
                name(comparison.names.right)
            }
            .frame(height: 26).background(Theme.raised)
            if rows.isEmpty {
                ContentUnavailableView(filter.isEmpty && hidden.isEmpty ? "No hay diferencias" : "Nada que mostrar con este filtro", systemImage: "equal.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            if row.isFolder { folder(row, folders[row.id] ?? Node()) } else if let entry = byPath[row.id] { file(row, entry) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .background(Theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("carpetas")
    }

    /// Which side has each folder, and how much changes inside.
    private func nodes(_ entries: [FolderComparison.Entry]) -> [String: Node] {
        var result: [String: Node] = [:]
        for entry in entries {
            var end = entry.path.startIndex
            while let slash = entry.path[end...].firstIndex(of: "/") {
                end = entry.path.index(after: slash)
                let id = String(entry.path[..<end])
                if entry.kind != .added { result[id, default: Node()].hasLeft = true }
                if entry.kind != .deleted { result[id, default: Node()].hasRight = true }
                if entry.kind != nil { result[id, default: Node()].changes += 1 }
            }
        }
        return result
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label("Tentáculo", systemImage: "arrow.left.arrow.right.square.fill").font(.headline).foregroundStyle(Theme.accent).fixedSize()
            Theme.border.frame(width: 1, height: 18)
            Text(isFolders ? "Carpetas" : "Ramas y etiquetas").font(.headline).fixedSize()
            TextField("Filtrar archivos", text: $filter).accessibilityLabel("Filtrar archivos").textFieldStyle(.roundedBorder).frame(maxWidth: 220)
            Spacer()
            HStack(spacing: 6) {
                chip(.modified, comparison.count(.modified), comparison.count(.modified) == 1 ? tr("distinto") : tr("distintos"), ChangeKind.modified.color, ChangeKind.modified.symbol)
                chip(.deleted, comparison.count(.deleted), tr("solo a la izquierda"), ChangeKind.deleted.color, "arrow.left")
                chip(.added, comparison.count(.added), tr("solo a la derecha"), ChangeKind.added.color, "arrow.right")
                chip(nil, comparison.count(nil), comparison.count(nil) == 1 ? tr("igual") : tr("iguales"), Theme.neutral, "equal")
            }
            .fixedSize()
            Spacer()
            Button("Cerrar comparación", systemImage: "xmark") { store.closeFolders() }
                .keyboardShortcut(.cancelAction).labelStyle(.iconOnly).help("Volver (Esc)")
        }
        .padding(.horizontal, 12).frame(height: 44).background(Theme.panel)
    }

    private var isFolders: Bool { if case .folders = comparison.source { true } else { false } }

    /// Says what each colour means, and hides it with a click.
    private func chip(_ kind: ChangeKind?, _ count: Int, _ title: String, _ color: Color, _ symbol: String) -> some View {
        let isOn = kind.map { !hidden.contains($0) } ?? showsEqual
        return Button {
            if let kind { hidden.formSymmetricDifference([kind]) } else { showsEqual.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.caption2.bold())
                Text("\(count) \(title)").font(.caption)
            }
            .foregroundStyle(isOn ? color : .secondary)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(color.opacity(isOn ? 0.16 : 0.04), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain).disabled(count == 0)
        .help(isOn ? "Ocultar" : "Mostrar")
        .accessibilityLabel("\(count) \(title)").accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func name(_ title: String) -> some View {
        Text(verbatim: title).font(.caption.bold()).lineLimit(1).truncationMode(.head)
            .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading).help(title)
    }

    // MARK: Rows

    private func cell(_ row: FileListRow, _ text: String, symbol: String, color: Color, exists: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 16)
            Text(verbatim: text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12 + CGFloat(row.depth) * 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .opacity(exists ? 1 : 0)
        .background(exists ? .clear : Theme.ink.opacity(0.03))
    }

    private func folder(_ row: FileListRow, _ node: Node) -> some View {
        let isClosed = closed.contains(row.id)
        return Button { closed.formSymmetricDifference([row.id]) } label: {
            HStack(spacing: 0) {
                cell(row, row.name, symbol: isClosed ? "folder.fill" : "folder", color: Theme.blue, exists: node.hasLeft)
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right").font(.caption2.bold()).rotationEffect(.degrees(isClosed ? 0 : 90))
                    if node.changes > 0 { Text(verbatim: "\(node.changes)").font(.caption.monospacedDigit()) }
                }
                .foregroundStyle(.secondary).frame(width: 64)
                cell(row, row.name, symbol: isClosed ? "folder.fill" : "folder", color: Theme.blue, exists: node.hasRight)
            }
            .frame(height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.name).accessibilityValue(isClosed ? tr("Cerrada") : tr("Abierta"))
    }

    private func file(_ row: FileListRow, _ entry: FolderComparison.Entry) -> some View {
        let color = entry.kind.map { FolderComparison.group($0)!.color } ?? Theme.neutral
        let state = switch entry.kind { case nil: tr("igual"); case .added: tr("solo a la derecha"); case .deleted: tr("solo a la izquierda"); default: tr("distinto") }
        return Button { Task { await store.compare(comparison.selection(of: entry)) } } label: {
            HStack(spacing: 0) {
                cell(row, entry.originalPath ?? row.name, symbol: "doc.text", color: color, exists: entry.kind != .added)
                Image(systemName: entry.kind == nil ? "equal" : entry.kind == .added ? "arrow.right" : entry.kind == .deleted ? "arrow.left" : "notequal")
                    .font(.caption.bold()).foregroundStyle(color).frame(width: 64)
                cell(row, row.name, symbol: "doc.text", color: color, exists: entry.kind != .deleted)
            }
            .frame(height: 26)
            .background(entry.kind == nil ? .clear : color.opacity(0.12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(entry.kind == nil)
        .help(entry.path)
        .accessibilityLabel("\(row.name), \(state)")
    }
}

/// Chooses two folders, or two branches, tags or commits.
struct CompareFoldersSheet: View {
    let store: RepositoryStore
    @State private var usesFolders: Bool
    @State private var left: URL?
    @State private var right: URL?
    @State private var base = ""
    @State private var head = ""
    @Environment(\.dismiss) private var dismiss

    init(store: RepositoryStore) {
        self.store = store
        _usesFolders = State(initialValue: false)
        _right = State(initialValue: store.client.root)
    }

    private var names: [String] {
        let branches = store.references.branches.map(\.name) + store.references.remoteBranches.map(\.fullName), known = Set(branches)
        // The whole name when a branch has the same one: each option must be different.
        return branches + Tag.newestFirst(store.references.tags).map { known.contains($0.name) ? $0.fullRef : $0.name }
    }

    private var isReady: Bool {
        usesFolders ? left != nil && right != nil && left?.standardizedFileURL != right?.standardizedFileURL : !base.isEmpty && !head.isEmpty && base != head
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Comparar carpetas o ramas").font(.title2.bold())
            Picker("Qué comparar", selection: $usesFolders) {
                Text("Ramas y etiquetas").tag(false)
                Text("Carpetas").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if usesFolders {
                Text("Elígelas o arrástralas desde el Finder. En un repositorio no cuenta lo que git ignora.").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    CompareSlot(title: tr("Izquierda"), file: $left, isFolder: true, start: store.client.root)
                    Button("Intercambiar", systemImage: "arrow.left.arrow.right") { (left, right) = (right, left) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.accent).help("Intercambiar")
                    CompareSlot(title: tr("Derecha"), file: $right, isFolder: true, start: store.client.root)
                }
            } else {
                Text("Todos los archivos de cada una, tal como están en su último commit.").foregroundStyle(.secondary)
                Form {
                    Picker("Izquierda", selection: $base) { ForEach(names, id: \.self) { Text(verbatim: $0).tag($0) } }
                    Picker("Derecha", selection: $head) { ForEach(names, id: \.self) { Text(verbatim: $0).tag($0) } }
                }
                if names.count < 2 { Text("Solo hay una rama. Crea otra para poder compararlas.").foregroundStyle(Theme.warning) }
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Comparar") {
                    dismiss()
                    Task {
                        if usesFolders { if let left, let right { await store.compareFolders(left, with: right) } } else { await store.compareTrees(base, with: head) }
                    }
                }
                .mainButton().keyboardShortcut(.defaultAction).disabled(!isReady)
            }
        }
        .padding(20).frame(width: 640)
        .onAppear {
            head = store.currentBranch?.name ?? names.first ?? ""
            base = [store.references.defaultBranch].compactMap { $0 }.first { $0 != head } ?? names.first { $0 != head } ?? ""
        }
    }
}

/// A place for a file or a folder: a click chooses it, and it takes what is dropped from the Finder.
struct CompareSlot: View {
    let title: String
    @Binding var file: URL?
    let isFolder: Bool
    let start: URL
    @State private var isChoosing = false

    var body: some View {
        Button { isChoosing = true } label: {
            VStack(spacing: 6) {
                Image(systemName: file == nil ? (isFolder ? "folder.badge.plus" : "doc.badge.plus") : (isFolder ? "folder.fill" : "doc.text.fill")).font(.title).foregroundStyle(Theme.accent)
                Text(file?.lastPathComponent ?? title).bold().lineLimit(1).truncationMode(.middle)
                Text(file.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath } ?? tr("Elegir…"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .padding(12).frame(maxWidth: .infinity, minHeight: 110)
            .background(Theme.background, in: .rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1, dash: file == nil ? [5] : [])) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title): \(file?.lastPathComponent ?? tr("sin elegir"))")
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [isFolder ? .folder : .data]) { result in
            if let chosen = try? result.get() { file = chosen }
        }
        .fileDialogDefaultDirectory(start)
        .dropDestination(for: URL.self) { files, _ in
            guard let chosen = files.first(where: { $0.isFileURL && $0.hasDirectoryPath == isFolder }) else { return false }
            file = chosen
            return true
        }
    }
}
