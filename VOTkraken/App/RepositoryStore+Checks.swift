import AppKit

/// A pull request that is merged as soon as its checks pass.
struct PendingMerge: Equatable {
    let method: MergeMethod
    let target: ReviewTarget
}

/// Follows the checks of the pull request on screen, so nobody has to keep asking.
extension RepositoryStore {
    var reviewChecks: [CheckRun] { review?.pullRequest.flatMap { checks[$0.number] } ?? [] }

    /// What git or a pending merge is doing, to warn before quitting.
    var workInProgress: String? {
        activity ?? pendingMerge?.target.pullRequest.map { tr("Fusionar #\($0.number) cuando pasen los checks") }
    }

    /// The branch has moved past what is being reviewed.
    var hasNewCommits: Bool { review.map { Self.hasMoved(mergeState, from: $0) } ?? false }

    private static func hasMoved(_ state: MergeState?, from target: ReviewTarget) -> Bool {
        // Bitbucket shortens the hash.
        guard let head = state?.head?.sha, !head.isEmpty else { return false }
        return !target.headHash.hasPrefix(head)
    }

    /// Reads the checks, with the steps of those that are running, and whether it can be merged. `nil` when it fails.
    private func read(_ target: ReviewTarget) async -> (checks: [CheckRun], state: MergeState)? {
        guard let forge, var pull = target.pullRequest else { return nil }
        let number = pull.number
        pull.head.sha = target.headHash
        async let state = try? forge.mergeState(number)
        // The steps only for those who are looking: the services limit how many requests can be made in an hour.
        let showsSteps = review == target
        async let runs = try? withSteps(forge.checks(for: pull), forge, limit: showsSteps ? 4 : 0)
        let (loadedRuns, loadedState) = await (runs, state)
        guard !Task.isCancelled else { return nil }
        if let loadedRuns {
            // Only what changed: views redraw on every write.
            if checks[number] != loadedRuns { checks[number] = loadedRuns }
            unreadChecks.remove(number)
        } else {
            unreadChecks.insert(number)
        }
        if let loadedState, review == target, mergeState != loadedState { mergeState = loadedState }
        guard let loadedRuns, let loadedState else { return nil }
        return (loadedRuns, loadedState)
    }

    /// Each one is a request, so only for the first ones that are running or have failed.
    private nonisolated func withSteps(_ runs: [CheckRun], _ forge: any Forge, limit: Int) async -> [CheckRun] {
        var runs = runs
        await withTaskGroup(of: (Int, [CheckStep]).self) { group in
            for index in runs.indices.filter({ runs[$0].jobID != nil && runs[$0].state != .passed && !runs[$0].isQueued }).prefix(limit) {
                group.addTask { [run = runs[index]] in (index, (try? await forge.steps(of: run)) ?? []) }
            }
            for await (index, steps) in group { runs[index].steps = steps }
        }
        return runs
    }

    func refreshPullRequest() async {
        guard let review else { return }
        _ = await read(review)
    }

    /// While its screen is open. Often when something is running, rarely when there is nothing to wait for.
    func followPullRequest() async {
        var quickReads = 0
        // GitHub only takes 60 requests an hour from those without an account.
        let slowest: Double? = isSignedIn ? nil : 300
        while !Task.isCancelled, let review, review.pullRequest?.isOpen == true, mergeState?.merged != true, mergeState?.isClosed != true {
            // Without anything running and with another app in front, the user is not looking.
            if pendingMerge?.target != review, reviewChecks.isRunning || NSApp.isActive || mergeState == nil { _ = await read(review) }
            // GitHub needs a few seconds to know whether a new pull request can be merged.
            let isSoon = mergeState?.mergeable == nil && quickReads < 8
            if isSoon { quickReads += 1 }
            try? await Task.sleep(for: .seconds(isSoon ? 2 : slowest ?? (unreadChecks.contains(review.pullRequest?.number ?? 0) ? 60 : reviewChecks.isRunning ? 10 : 45)))
        }
    }

    /// The same for the list: only the pull requests with something running.
    func followListedChecks() async {
        guard isSignedIn else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let forge else { continue }
            let running = (pullRequests ?? []).filter { $0.isOpen && checks[$0.number]?.isRunning == true }
            await withTaskGroup(of: (Int, [CheckRun]?).self) { group in
                for pull in running.prefix(5) { group.addTask { (pull.number, try? await forge.checks(for: pull)) } }
                for await (number, runs) in group where runs != nil && !Task.isCancelled { checks[number] = runs }
            }
        }
    }

    func rerun(_ check: CheckRun) async {
        guard let forge, let review else { return }
        do {
            try await forge.rerun(check)
            // The service takes a moment to put it in the queue.
            try? await Task.sleep(for: .seconds(2))
            _ = await read(review)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Opens the review again with what has been pushed since. The comments not sent yet stay.
    func loadNewCommits() async {
        guard let pull = review?.pullRequest else { return }
        await review(pull)
    }

    // MARK: Merging when the checks pass

    /// There is something to wait for, and nothing that waiting will not solve.
    var canWaitToMerge: Bool {
        guard let mergeState, pendingMerge == nil, mergeState.merged != true, !mergeState.isClosed, !hasNewCommits else { return false }
        return reviewChecks.summary == .running && mergeState.mergeable != false && mergeState.mergeableState != "draft"
    }

    func confirmMergeWhenReady(_ method: MergeMethod) {
        guard let review, let pull = review.pullRequest else { return }
        // Better now than after waiting for all of them.
        guard isSignedIn else { return errorMessage = ForgeError(kind: forgeRemote?.repository.kind ?? .gitHub, status: 401, message: "").localizedDescription }
        confirmation = Confirmation(
            title: tr("¿Fusionar #\(pull.number) en \(pull.base.ref) cuando pasen los checks?"),
            message: tr("Método: \(method.title). Se fusiona en \(forgeName), para todo el equipo, solo si pasan todos y nadie envía más commits. Deja esta pestaña abierta hasta entonces."),
            button: tr("Fusionar cuando pasen")
        ) { self.mergeWhenReady(review, method) }
    }

    func mergeWhenReady(_ target: ReviewTarget, _ method: MergeMethod, every pause: Duration = .seconds(10)) {
        cancelPendingMerge()
        let pending = PendingMerge(method: method, target: target)
        pendingMerge = pending
        waiting = Task { await wait(for: pending, every: pause) }
    }

    func cancelPendingMerge() {
        waiting?.cancel()
        waiting = nil
        pendingMerge = nil
    }

    private func wait(for pending: PendingMerge, every pause: Duration) async {
        var calmReads = 0, failures = 0
        while !Task.isCancelled, pendingMerge == pending {
            let found = await read(pending.target)
            guard !Task.isCancelled, pendingMerge == pending else { return }
            if let (runs, state) = found {
                failures = 0
                if state.merged == true || state.isClosed { return pendingMerge = nil }
                if let reason = Self.reasonToStop(runs, state, pending.target) { return stopWaiting(reason, pending) }
                // Twice in a row: a check that waits for another one appears a moment after that one ends.
                calmReads = !runs.isRunning && state.canMerge ? calmReads + 1 : 0
                if calmReads >= 2, !isBusy {
                    pendingMerge = nil
                    if await merge(pending.target, pending.method) { await announce(tr("Fusionada en \(pending.target.baseName)"), pending) }
                    return
                }
            } else {
                failures += 1
                if failures == 5 { return stopWaiting(tr("No se sabe cómo van los checks"), pending) }
            }
            try? await Task.sleep(for: pause)
        }
    }

    private static func reasonToStop(_ runs: [CheckRun], _ state: MergeState, _ target: ReviewTarget) -> String? {
        if let failed = runs.first(where: { $0.state == .failed }) { return tr("Ha fallado «\(failed.name)»") }
        if hasMoved(state, from: target) { return tr("La rama tiene commits nuevos") }
        return state.mergeable == false ? tr("Hay conflictos con la rama base") : nil
    }

    private func stopWaiting(_ reason: String, _ pending: PendingMerge) {
        pendingMerge = nil
        let number = pending.target.pullRequest?.number ?? 0
        errorMessage = tr("\(reason), así que #\(number) no se ha fusionado.")
        Task { await announce(reason, pending) }
    }

    /// The user may be in another app. Without permission for alerts, macOS says nothing.
    private func announce(_ title: String, _ pending: PendingMerge) async {
        guard let pull = pending.target.pullRequest, !NSApp.isActive else { return }
        await Notifier.send(ForgeWatch.Event(title: title, body: "#\(pull.number) \(pull.title)", number: pull.number), folder: client.root)
    }
}
