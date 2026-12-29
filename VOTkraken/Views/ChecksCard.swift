import SwiftUI

/// The checks of the pull request under review, as they go.
struct ChecksCard: View {
    let store: RepositoryStore
    @State private var showsPassed = false

    var body: some View {
        let runs = store.reviewChecks.byUrgency, passed = runs.filter { $0.state == .passed }
        // While something is running or has failed, what went well only takes up room.
        let folds = passed.count > 3 && passed.count < runs.count
        if !runs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Checks").font(.headline)
                    Text("\(runs.finishedCount) de \(runs.count) terminados").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    if runs.isRunning { Text("Se actualiza solo").font(.caption).foregroundStyle(.secondary) }
                }
                if runs.isRunning {
                    ProgressView(value: Double(runs.finishedCount), total: Double(runs.count)).tint(Theme.accent)
                        .accessibilityLabel("Checks terminados")
                }
                ForEach(runs.filter { !folds || showsPassed || $0.state != .passed }, id: \.self) { CheckRow(store: store, run: $0) }
                if folds {
                    Button(showsPassed ? "Ocultar los correctos" : "Ver los \(passed.count) correctos") { showsPassed.toggle() }
                        .buttonStyle(.link)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.panel, in: .rect(cornerRadius: 8))
        } else if let number = store.review?.pullRequest?.number, store.unreadChecks.contains(number) {
            Label("No se pudieron leer los checks", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

struct CheckRow: View {
    let store: RepositoryStore
    let run: CheckRun
    /// Closes the popover it is in, because the log opens in a sheet.
    var willShowLog: () -> Void = {}
    @State private var isAsking = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CheckIcon(state: run.state, isQueued: run.isQueued)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: run.name).lineLimit(1).truncationMode(.middle)
                if let step = run.currentStep {
                    Text(verbatim: "\(position(of: step)) · \(step.name)").font(.caption).lineLimit(1)
                        .foregroundStyle(run.state == .failed ? Theme.removed : .secondary)
                }
            }
            Spacer(minLength: 12)
            time.font(.caption).foregroundStyle(.secondary).monospacedDigit()
            if run.state == .failed, run.jobID != nil, store.review != nil {
                Button("Repetir") {
                    isAsking = true
                    Task { await store.rerun(run); isAsking = false }
                }
                .disabled(isAsking).help("Vuelve a ejecutar este check en \(store.forgeName)")
            }
            if run.logID != nil { Button("Ver registro") { willShowLog(); Task { await store.showLog(of: run) } } }
            if let url = run.url, url.isWeb { Link("Abrir", destination: url) }
        }
        .controlSize(.small)
    }

    private func position(of step: CheckStep) -> String {
        tr("Paso \((run.steps.firstIndex(of: step) ?? 0) + 1) de \(run.steps.count)")
    }

    @ViewBuilder
    private var time: some View {
        if run.isQueued {
            Text("En cola")
        } else if let started = run.started {
            if run.state == .running {
                Text(started, style: .timer).accessibilityLabel("Tiempo en marcha")
            } else if let finished = run.finished, finished >= started {
                Text(verbatim: Self.duration(from: started, to: finished))
            }
        }
    }

    static func duration(from start: Date, to end: Date) -> String {
        Duration.seconds(end.timeIntervalSince(start).rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}

struct CheckIcon: View {
    let state: CheckRun.State
    var isQueued = false

    var body: some View {
        switch state {
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.removed).accessibilityLabel("Checks fallidos")
        case .running where isQueued: Image(systemName: "clock").foregroundStyle(.secondary).accessibilityLabel("En cola")
        case .running: Image(systemName: "clock.fill").foregroundStyle(Theme.warning).accessibilityLabel("Checks en curso")
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.added).accessibilityLabel("Checks correctos")
        }
    }
}
