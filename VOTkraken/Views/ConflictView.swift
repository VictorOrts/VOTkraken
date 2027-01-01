import SwiftUI

struct ConflictView: View {
    let store: RepositoryStore
    let file: FileChange

    private enum Content {
        case loading, unsupported(String), markers
        /// Another program took the markers away, or git remembered the solution.
        case solved([String])
    }

    @State private var content = Content.loading
    @State private var conflict: ConflictFile?
    @State private var reloads = 0

    private struct Reading: Equatable { let file: FileChange; let count: Int }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            switch content {
            case .loading: ProgressView().frame(maxHeight: .infinity)
            case .unsupported(let reason):
                ContentUnavailableView("Elige un lado para todo el archivo", systemImage: "arrow.triangle.merge",
                                       description: Text(reason))
            case .solved(let lines):
                Label("Ya no hay marcadores de conflicto: lo has resuelto fuera de aquí o git ha repetido una solución anterior. Revisa el resultado antes de prepararlo.",
                      systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                text(lines)
            case .markers:
                if conflict?.isUTF8 == false {
                    Label("Este archivo no está en UTF-8. Puedes elegir una versión de cada conflicto, pero no editarla aquí: se estropearían las tildes.",
                          systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                segments
            }
        }
        .task(id: Reading(file: file, count: reloads)) { await load() }
    }

    private var toolbar: some View {
        HStack {
            Menu("Todo el archivo") {
                Button(sideTitle(.ours)) { Task { await store.resolve(file, using: .ours) } }
                Button(sideTitle(.theirs)) { Task { await store.resolve(file, using: .theirs) } }
            }
            .fixedSize()
            Button("Recargar") { reloads += 1 }
            if conflict != nil {
                Button("Resolver en Tentáculo", systemImage: "arrow.left.arrow.right.square") { store.isComparing = true }
                    .keyboardShortcut("d").help("Las dos versiones enteras y el resultado (⌘D)")
            }
            Spacer()
            if case .solved = content {
                Button("Volver a resolver") { Task { await store.reopenConflict(file) } }.help("Trae de nuevo los marcadores de conflicto")
                Button("Preparar") { Task { await store.stage([file]) } }.mainButton()
            }
            if let conflict {
                Text(conflict.unresolvedCount == 0 ? "Todo resuelto"
                     : "Pendientes: \(conflict.unresolvedCount) de \(conflict.conflicts.count)")
                    .foregroundStyle(conflict.unresolvedCount == 0 ? Theme.added : Theme.warning)
                Button("Guardar y preparar") { Task { await store.save(conflict, to: file.path) } }
                    .mainButton()
                    .disabled(conflict.unresolvedCount > 0)
            }
        }
        .disabled(store.isBusy)
        .padding(10)
        .background(Theme.warning.opacity(0.1))
    }

    private func sideTitle(_ side: ConflictSide) -> String {
        let code = Array(file.conflictCode ?? "UU")
        let isDeleted = code[side == .ours ? 0 : 1] == "D"
        return (side == .ours ? tr("Usar la versión actual (HEAD)") : tr("Usar la versión entrante"))
            + (isDeleted ? tr(": eliminar el archivo") : "")
    }

    private func load() async {
        conflict = nil
        if file.isDeleteConflict {
            content = .unsupported(tr("Un lado eliminó el archivo y el otro lo modificó."))
        } else {
            content = .loading
            // A huge file must not freeze the window.
            let (parsed, solved) = await Task.detached { [client = store.client, file] in
                let data = try? client.readFile(file.path)
                return (data.flatMap { ConflictFile($0) }, data.flatMap { ConflictFile.solvedLines($0, code: file.conflictCode) })
            }.value
            guard !Task.isCancelled else { return }
            conflict = parsed
            content = parsed != nil ? .markers : solved.map(Content.solved)
                ?? .unsupported(tr("El archivo es binario o sus marcadores de conflicto no están claros."))
        }
    }

    private func text(_ lines: [String]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { index in
                    Text(verbatim: lines[index]).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
                }
            }
        }
    }

    private var segments: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(conflict?.segments ?? []) { segment in
                    switch segment {
                    case .common(_, let data): CommonSegment(text: String(decoding: data, as: UTF8.self))
                    case .conflict(let block):
                        ConflictBlock(conflict: block, isEditable: conflict?.isUTF8 == true) { conflict?.resolve(block.id, with: $0) }
                    }
                }
            }
        }
    }
}

/// Unconflicted text, reduced to a little context around its edges.
private struct CommonSegment: View {
    let text: String
    @State private var isExpanded = false

    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 12 && !isExpanded {
            code(lines.prefix(4))
            Button("Mostrar \(lines.count - 8) líneas sin conflicto") { isExpanded = true }
                .buttonStyle(.link)
                .padding(.vertical, 6).padding(.horizontal, 14)
            code(lines.suffix(4))
        } else {
            code(lines[...])
        }
    }

    private func code(_ lines: ArraySlice<Substring>) -> some View {
        Text(lines.joined(separator: "\n"))
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
    }
}

private struct ConflictBlock: View {
    let conflict: ConflictFile.Conflict
    let isEditable: Bool
    let resolve: (ConflictFile.Resolution?) -> Void

    private var customText: String? {
        if case .custom(let text) = conflict.resolution { text } else { nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                side(tr("Actual · \(conflict.oursLabel)"), conflict.oursText, Theme.accent,
                     isChosen: [.ours, .oursThenTheirs, .theirsThenOurs].contains(conflict.resolution)) { resolve(.ours) }
                side(tr("Entrante · \(conflict.theirsLabel)"), conflict.theirsText, Theme.lane(1),
                     isChosen: [.theirs, .oursThenTheirs, .theirsThenOurs].contains(conflict.resolution)) { resolve(.theirs) }
            }
            HStack {
                Button("Ambos: actual primero") { resolve(.oursThenTheirs) }
                Button("Ambos: entrante primero") { resolve(.theirsThenOurs) }
                Button("Editar") {
                    let start = conflict.result ?? conflict.ours + conflict.theirs
                    resolve(.custom(String(decoding: start, as: UTF8.self)))
                }
                .disabled(!isEditable)
                Spacer()
                if conflict.resolution != nil { Button("Deshacer elección") { resolve(nil) } }
            }
            .controlSize(.small)
            if let customText {
                TextEditor(text: Binding(get: { customText }, set: { resolve(.custom($0)) }))
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(minHeight: 90, maxHeight: 260)
                    .background(Theme.background, in: .rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.accent) }
                    .accessibilityLabel("Resultado del conflicto")
            }
        }
        .padding(10)
        .background(Theme.panel)
        .overlay(alignment: .leading) {
            (conflict.resolution == nil ? Theme.warning : Theme.added).frame(width: 3)
        }
        .padding(.vertical, 6)
    }

    private func side(_ title: String, _ text: String, _ color: Color, isChosen: Bool,
                      choose: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.caption.bold()).foregroundStyle(color).lineLimit(1)
                Spacer()
                Button(isChosen ? "Elegido" : "Usar", action: choose).controlSize(.small)
            }
            Text(text.isEmpty ? "(vacío)" : text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(text.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(color.opacity(isChosen ? 0.22 : 0.08), in: .rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).stroke(color.opacity(isChosen ? 0.9 : 0.25)) }
    }
}
