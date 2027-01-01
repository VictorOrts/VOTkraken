import SwiftUI

extension View {
    /// The one button of a screen that does what the screen is for.
    func mainButton() -> some View { buttonStyle(.borderedProminent).tint(Theme.button) }
    /// The app's own background instead of the system's grey.
    func sheetStyle() -> some View { presentationBackground(Theme.panel) }
    /// A list set into a sheet.
    func listWell() -> some View { scrollContentBackground(.hidden).background(Theme.background, in: .rect(cornerRadius: 8)) }
}

/// Coloured symbol next to text in the usual colour.
struct TintedLabel: View {
    let title: String
    let symbol: String
    let color: Color

    init(_ title: String, _ symbol: String, _ color: Color) {
        self.title = title
        self.symbol = symbol
        self.color = color
    }

    var body: some View {
        Label { Text(verbatim: title) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }
}

/// Initials on a colour that is always the same for one person.
struct Avatar: View {
    let name: String
    var size: CGFloat = 32

    var body: some View {
        Text(name.initials)
            .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.person(name).gradient, in: .circle)
            .accessibilityHidden(true)
    }
}

/// How many files of each kind: "✎ 3  + 1".
struct ChangeSummary: View {
    let files: [FileChange]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Self.counts(files), id: \.kind) { item in
                HStack(spacing: 3) {
                    Image(systemName: item.kind.symbol).font(.caption2.bold())
                    Text("\(item.count)").monospacedDigit()
                }
                .foregroundStyle(item.kind.color)
                .help(item.kind.label)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(item.kind.label): \(item.count)")
            }
        }
        .font(.caption.weight(.semibold))
    }

    /// New files count as added whether or not git follows them yet.
    nonisolated static func counts(_ files: [FileChange]) -> [(kind: ChangeKind, count: Int)] {
        let totals = Dictionary(grouping: files) { $0.kind == .untracked ? .added : $0.kind == .typeChanged ? .modified : $0.kind }.mapValues(\.count)
        let order: [ChangeKind] = [.conflicted, .modified, .added, .deleted, .renamed, .copied]
        return order.compactMap { kind in totals[kind].map { (kind, $0) } }
    }
}

/// "Hoy, 9:04", "Ayer, 7:39" and only the day for anything older.
enum ShortDate {
    private static func formatter(time: DateFormatter.Style) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = time
        formatter.doesRelativeDateFormatting = true
        return formatter
    }
    private static let recent = formatter(time: .short), old = formatter(time: .none)

    static func text(_ date: Date) -> String {
        let calendar = Calendar.current
        let text = (calendar.isDateInToday(date) || calendar.isDateInYesterday(date) ? recent : old).string(from: date)
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// The two parts of a commit message, stored as git expects them.
struct CommitText: Equatable {
    var title: String
    var body: String

    init(_ message: String) {
        // GitHub writes them with the endings of Windows when they are made on the web.
        let parts = message.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        title = parts.first.map(String.init) ?? ""
        let rest = parts.count > 1 ? parts[1] : ""
        body = String(rest.hasPrefix("\n") ? rest.dropFirst() : rest)
    }

    var message: String { body.isEmpty ? title : title + "\n\n" + body }

    /// The body as people read it, and who else signs it. Git keeps them in the last lines.
    var credits: (body: String, coauthors: [String]) {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false), names: [String] = []
        while let last = lines.last {
            let isCoauthor = last.lowercased().hasPrefix("co-authored-by:")
            guard isCoauthor || last.allSatisfy(\.isWhitespace) else { break }
            lines.removeLast()
            guard isCoauthor else { continue }
            let person = last.dropFirst("co-authored-by:".count)
            let name = person.prefix { $0 != "<" }.trimmingCharacters(in: .whitespaces)
            names.insert(name.isEmpty ? person.trimmingCharacters(in: .whitespaces) : name, at: 0)
        }
        return (lines.joined(separator: "\n"), names)
    }
}

/// Files as they are shown: a flat list, or folders that can be closed.
struct FileListRow: Identifiable, Equatable {
    let id: String
    let name: String
    let depth: Int
    let isFolder: Bool

    static func tree(_ paths: [String], closed: Set<String>) -> [FileListRow] {
        var rows: [FileListRow] = []
        func add(_ nodes: [PathNode], _ depth: Int) {
            for var node in nodes {
                var name = node.name
                // A folder with nothing but another folder inside takes one line.
                while let children = node.children, children.count == 1, children[0].children != nil {
                    node = children[0]
                    name += "/" + node.name
                }
                rows.append(FileListRow(id: node.id, name: name, depth: depth, isFolder: node.children != nil))
                if let children = node.children, !closed.contains(node.id) { add(children, depth + 1) }
            }
        }
        add(PathNode.tree(paths), 0)
        return rows
    }
}

/// Compared by its files, so typing the commit message does not arrange thousands of them again.
struct FileList: View, Equatable {
    nonisolated static func == (a: FileList, b: FileList) -> Bool { a.store === b.store && a.files == b.files }

    static let treeKey = "files.asTree"
    let store: RepositoryStore
    let files: [FileSelection]
    @AppStorage(treeKey) private var asTree = false
    @State private var closed: Set<String> = []

    var body: some View {
        LazyVStack(spacing: 1) {
            if asTree {
                let byPath = Dictionary(files.map { ($0.file.path, $0) }) { first, _ in first }
                let inside = Self.byFolder(files)
                ForEach(FileListRow.tree(files.map(\.file.path), closed: closed)) { row in
                    if row.isFolder {
                        FolderRow(store: store, row: row, files: inside[row.id[...]] ?? [], isClosed: closed.contains(row.id)) {
                            closed.formSymmetricDifference([row.id])
                        }
                    } else if let file = byPath[row.id] {
                        FileRow(store: store, selection: file, depth: row.depth)
                    }
                }
            } else {
                ForEach(files, id: \.self) { FileRow(store: store, selection: $0) }
            }
        }
    }

    /// Everything inside each folder, however deep. All at once: looking through every file for each folder is slow with thousands of them.
    nonisolated static func byFolder(_ files: [FileSelection]) -> [Substring: [FileSelection]] {
        var result: [Substring: [FileSelection]] = [:]
        for file in files {
            let path = file.file.path
            var end = path.startIndex
            while let slash = path[end...].firstIndex(of: "/") {
                end = path.index(after: slash)
                result[path[..<end], default: []].append(file)
            }
        }
        return result
    }
}

/// Switches every file list between folders and a flat list.
struct FileListModeButton: View {
    @AppStorage(FileList.treeKey) private var asTree = false

    var body: some View {
        Button(asTree ? "Ver como lista" : "Ver por carpetas", systemImage: asTree ? "list.bullet" : "list.bullet.indent") { asTree.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
            .help(asTree ? "Ver como lista" : "Ver por carpetas")
    }
}

private struct FolderRow: View {
    let store: RepositoryStore
    let row: FileListRow
    let files: [FileSelection]
    let isClosed: Bool
    let toggle: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.caption2.bold()).rotationEffect(.degrees(isClosed ? 0 : 90)).frame(width: 10)
                    Image(systemName: "folder.fill").foregroundStyle(Theme.blue)
                    Text(row.name).lineLimit(1).truncationMode(.middle)
                    if isClosed { Text("\(files.count)").font(.caption.monospacedDigit()) }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isClosed ? "Cerrada" : "Abierta")
            if isHovering, !store.isBusy, let source = files.first?.source {
                switch source {
                case .unstaged: Button("Preparar") { Task { await store.stage(files.map(\.file)) } }.controlSize(.small)
                case .staged: Button("Quitar") { Task { await store.unstage(files.map(\.file)) } }.controlSize(.small)
                case .commit, .range, .files: EmptyView()
                }
            }
        }
        .padding(.leading, 8 + CGFloat(row.depth) * 14).padding(.trailing, 8)
        .frame(height: 26)
        .background(isHovering ? Theme.raised : .clear, in: .rect(cornerRadius: 6))
        .onHover { isHovering = $0 }
        .help(row.id)
    }
}

extension Binding {
    /// One row of an editable list. `ForEach($list)` looks rows up by position, and a text field
    /// that is still on screen when its row is removed would read past the end and close the app.
    func row<Row: Identifiable & Sendable>(_ row: Row) -> Binding<Row> where Value == [Row] {
        Binding<Row> {
            wrappedValue.first { $0.id == row.id } ?? row
        } set: { new in
            if let index = wrappedValue.firstIndex(where: { $0.id == row.id }) { wrappedValue[index] = new }
        }
    }
}
