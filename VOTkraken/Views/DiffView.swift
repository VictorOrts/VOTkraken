import SwiftUI

struct DiffView: View {
    let store: RepositoryStore
    let selection: FileSelection

    /// Partial staging needs a plain modification; renames and untracked files are staged whole.
    private var hunkAction: String? {
        guard selection.file.originalPath == nil else { return nil }
        switch selection.source {
        case .unstaged where ![.untracked, .conflicted].contains(selection.file.kind): return "Preparar fragmento"
        case .staged: return "Quitar fragmento"
        default: return nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(selection.file.path).font(.headline).lineLimit(1).truncationMode(.head)
                if let diff = store.diff {
                    Text("+\(diff.additions)").foregroundStyle(Theme.added)
                    Text("−\(diff.deletions)").foregroundStyle(Theme.removed)
                }
                Spacer()
                Button("Cerrar", systemImage: "xmark") { store.closeDiff() }
                    .keyboardShortcut(.cancelAction)
                    .labelStyle(.iconOnly)
                    .help("Volver al grafo (Esc)")
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(Theme.panel)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let diff = store.diff {
            if diff.isBinary {
                ContentUnavailableView("Archivo binario", systemImage: "doc.zipper")
            } else if diff.hunks.isEmpty {
                ContentUnavailableView("Sin cambios de contenido", systemImage: "doc")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(diff.hunks) { hunk in
                            Section {
                                ForEach(hunk.lines) { DiffLineRow(line: $0) }
                            } header: { header(hunk) }
                        }
                    }
                }
            }
        } else {
            ProgressView()
        }
    }

    private func header(_ hunk: DiffHunk) -> some View {
        HStack {
            Text(hunk.header).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if let hunkAction {
                Button(hunkAction) { Task { await store.toggleStaging(of: hunk) } }
                    .controlSize(.small)
                    .disabled(store.isBusy)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Theme.raised)
    }
}

private struct DiffLineRow: View {
    let line: DiffLine

    private var style: (marker: String, color: Color) {
        switch line.kind {
        case .added: ("+", Theme.added)
        case .removed: ("−", Theme.removed)
        case .context, .note: (" ", .clear)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            number(line.oldNumber)
            number(line.newNumber)
            Text(style.marker).foregroundStyle(style.color).frame(width: 20)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundStyle(line.kind == .note ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 1)
        .background(style.color.opacity(0.13))
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "").foregroundStyle(.tertiary).frame(width: 46, alignment: .trailing)
    }
}
