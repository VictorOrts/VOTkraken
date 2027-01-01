import Charts
import SwiftUI

struct GitFlowSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var config: GitFlowConfig?
    @State private var draft = GitFlowConfig()
    @State private var hasLoaded = false
    @State private var kind = GitFlowKind.feature
    @State private var name = ""
    @State private var deletesBranch = true

    private var active: [Branch] {
        guard let config else { return [] }
        return store.references.branches.filter { config.parse($0.name) != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Git Flow").font(.title2.bold())
            if !hasLoaded { ProgressView() } else if let config { flow(config) } else { setup }
        }
        .padding(20).frame(width: 480)
        .task { await load() }
    }

    private func load() async {
        config = await store.client.gitFlow()
        if !store.references.branches.contains(where: { $0.name == "main" }), store.references.branches.contains(where: { $0.name == "master" }) {
            draft.main = "master"
        }
        hasLoaded = true
    }

    private var setup: some View {
        Group {
            Text("Trabaja con una rama estable y otra de desarrollo. Si la de desarrollo no existe, se crea.").foregroundStyle(.secondary)
            Form {
                TextField("Rama estable", text: $draft.main)
                TextField("Rama de desarrollo", text: $draft.develop)
                TextField("Prefijo de feature", text: $draft.feature)
                TextField("Prefijo de release", text: $draft.release)
                TextField("Prefijo de hotfix", text: $draft.hotfix)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Configurar") {
                    let config = draft, branches = store.references.branches.map(\.name)
                    act(closing: false, tr("Configurando Git Flow")) { try await $0.setUpGitFlow(config, branches: branches) }
                }
                .mainButton()
                .disabled(store.isBusy || draft.main.isEmpty || draft.develop.isEmpty || draft.main == draft.develop)
            }
        }
    }

    private func flow(_ config: GitFlowConfig) -> some View {
        Group {
            GroupBox("Empezar") {
                VStack(alignment: .leading) {
                    Picker("Tipo", selection: $kind) { ForEach(GitFlowKind.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                    HStack {
                        TextField(kind.isPublished ? "Versión" : "Nombre", text: $name)
                            .accessibilityLabel(kind.isPublished ? Text("Versión") : Text("Nombre")).textFieldStyle(.roundedBorder)
                        Button("Crear") {
                            let kind = kind, name = name
                            act(tr("Creando rama")) { try await $0.startFlow(kind, name: name, config: config) }
                        }
                        .disabled(name.isEmpty || store.isBusy)
                    }
                    Text("Crea \(config.prefix(kind))\(name) desde \(config.start(kind)).").font(.caption).foregroundStyle(.secondary)
                }
                .padding(6)
            }
            GroupBox("Terminar") {
                VStack(alignment: .leading) {
                    if active.isEmpty { Text("No hay ramas de Git Flow abiertas.").foregroundStyle(.secondary) }
                    ForEach(active) { branch in
                        HStack {
                            Text(branch.name).fontWeight(branch.isCurrent ? .bold : .regular)
                            Spacer()
                            Button("Terminar") {
                                let deletes = deletesBranch
                                act(tr("Terminando \(branch.name)")) { try await $0.finishFlow(branch.name, config: config, deletingBranch: deletes) }
                            }
                            .disabled(store.isBusy || !store.status.isClean)
                        }
                    }
                    Toggle("Eliminar la rama al terminar", isOn: $deletesBranch)
                    Text("Las features se fusionan en \(config.develop). Releases y hotfixes, también en \(config.main), con una etiqueta.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !store.status.isClean { Text("Haz commit o stash de tus cambios antes de terminar.").font(.caption).foregroundStyle(Theme.warning) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            HStack { Spacer(); Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }

    /// Closes first, so a conflict or an error shows on the main window.
    private func act(closing: Bool = true, _ title: String, _ work: @escaping @Sendable (GitClient) async throws -> Void) {
        if closing { dismiss() }
        Task {
            await store.perform(title, work)
            if !closing {
                await load()
                if config == nil { dismiss() } // The error alert needs the window.
            }
        }
    }
}

struct StatisticsSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var days = 365
    @State private var author: String?
    @State private var data: Data?
    @State private var statistics: RepositoryStatistics?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Estadísticas").font(.title2.bold())
                Spacer()
                Picker("Periodo", selection: $days) {
                    Text("30 días").tag(30)
                    Text("Un año").tag(365)
                    Text("Todo").tag(0)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let failure { Text(failure).foregroundStyle(Theme.removed) }
            if let statistics {
                if statistics.authors.isEmpty {
                    ContentUnavailableView("Sin commits en este periodo", systemImage: "chart.bar")
                } else {
                    HStack(alignment: .top, spacing: 20) {
                        authors(statistics).frame(width: 250)
                        charts(statistics)
                    }
                }
            } else if failure == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
            HStack {
                Text("Rama actual, sin merges.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 820, height: 560)
        .task(id: days) {
            do {
                failure = nil
                let loaded = try await store.client.commitDates(days: days == 0 ? nil : days)
                let new = await Self.compute(loaded, nil)
                guard !Task.isCancelled else { return }
                (data, author, statistics) = (loaded, nil, new)
            } catch is CancellationError {} catch { failure = error.localizedDescription }
        }
        // Choosing another one cancels the previous, which could finish later.
        .task(id: author) {
            guard let data else { return }
            let new = await Self.compute(data, author)
            if !Task.isCancelled { statistics = new }
        }
    }

    private nonisolated static func compute(_ data: Data, _ author: String?) async -> RepositoryStatistics {
        RepositoryStatistics(data, author: author)
    }

    private func authors(_ statistics: RepositoryStatistics) -> some View {
        List(selection: $author) {
            Section("Autores · \(statistics.authors.count)") {
                ForEach(statistics.authors.prefix(200)) { item in
                    HStack {
                        Text(item.key).lineLimit(1)
                        Spacer()
                        Text("\(item.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .tag(item.key)
                }
            }
        }
        .listWell()
        .help("Elige un autor para ver solo sus commits")
    }

    private func charts(_ statistics: RepositoryStatistics) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(statistics.total) commits").font(.headline)
                if let author {
                    Text("de \(author)").foregroundStyle(.secondary)
                    Button("Ver todos") { self.author = nil }.controlSize(.small)
                }
            }
            Text("Por semana").font(.callout).foregroundStyle(.secondary)
            Chart(statistics.weeks) { BarMark(x: .value("Semana", $0.key, unit: .weekOfYear), y: .value("Commits", $0.count)) }
                .foregroundStyle(Theme.accent)
                .chartXScale(domain: statistics.shownWeeks)
            Text("Por hora del día").font(.callout).foregroundStyle(.secondary)
            Chart(statistics.hours) { BarMark(x: .value("Hora", $0.key), y: .value("Commits", $0.count), width: 9) }
                .foregroundStyle(Theme.accent)
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis { AxisMarks(values: [0, 6, 12, 18, 23]) { AxisValueLabel(); AxisGridLine() } }
        }
    }
}
