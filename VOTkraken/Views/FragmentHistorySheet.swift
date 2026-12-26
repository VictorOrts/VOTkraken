import SwiftUI

private struct VersionLine: Identifiable {
    let id: String
    let line: DiffLine
}

/// Every version of a few lines of code.
struct FragmentHistorySheet: View {
    let store: RepositoryStore
    let request: FragmentRequest
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [FragmentVersion]?
    @State private var failure: String?

    var body: some View {
        let highlighter = SyntaxHighlighter(fileName: (request.path as NSString).lastPathComponent)
        VStack(alignment: .leading, spacing: 12) {
            Text("Historial del fragmento").font(.title2.bold())
            Text("\(request.path) · líneas \(request.lines.lowerBound)–\(request.lines.upperBound)")
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            if let failure {
                Text(failure).foregroundStyle(Theme.removed).textSelection(.enabled).frame(maxHeight: .infinity, alignment: .top)
            } else if let versions {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(versions) { version in
                            Section {
                                // Line IDs repeat between diffs, and a lazy stack would drop them.
                                let states = highlighter?.states(version.diff.hunks) ?? [:]
                                ForEach(version.diff.hunks.flatMap(\.lines).map { VersionLine(id: "\(version.id)-\($0.id)", line: $0) }) {
                                    DiffLineRow(line: $0.line, highlighter: highlighter, state: states[$0.line.id] ?? .code, query: "", isSelected: false, hint: "", toggle: nil)
                                }
                            } header: { header(version.commit) }
                        }
                    }
                }
                .background(Theme.background, in: .rect(cornerRadius: 6))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 820, height: 600)
        .task {
            do {
                versions = try await store.client.fragmentHistory(request.path, lines: request.lines, at: request.hash)
            } catch { failure = error.localizedDescription }
        }
    }

    private func header(_ commit: Commit) -> some View {
        HStack {
            Text(commit.subject).bold().lineLimit(1)
            Spacer()
            Text(commit.author).foregroundStyle(.secondary)
            Text(commit.date, format: .dateTime.day().month().year()).foregroundStyle(.secondary)
            Button(commit.shortHash) {
                dismiss()
                Task { await store.showInGraph(commit.hash) }
            }
            .buttonStyle(.link).help("Ver en el grafo")
        }
        .font(.callout).padding(.horizontal, 12).frame(height: 32).background(Theme.raised)
    }
}
