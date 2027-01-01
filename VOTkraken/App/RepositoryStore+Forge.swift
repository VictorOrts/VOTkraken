import Foundation

/// GitHub, GitLab or Bitbucket.
extension RepositoryStore {
    var forgeRemote: (remote: Remote, repository: ForgeRepository)? {
        // In forks, pull requests live in the upstream repository.
        let ordered = remotes.filter { $0.name == "upstream" } + remotes.filter { $0.name == "origin" } + remotes
        for remote in ordered {
            if let repository = ForgeRepository(address: remote.address) { return (remote, repository) }
        }
        return nil
    }

    /// The branch it follows, whose name may be another one.
    private func upstream(of branch: Branch) -> (remote: Remote, name: String)? {
        // A remote may have slashes in its name, and be the beginning of another's.
        guard let upstream = branch.upstream,
              let remote = remotes.filter({ upstream.hasPrefix($0.name + "/") }).max(by: { $0.name.count < $1.name.count }) else { return nil }
        return (remote, String(upstream.dropFirst(remote.name.count + 1)))
    }

    /// What it is called in the service.
    func publishedName(of branch: Branch) -> String { upstream(of: branch)?.name ?? branch.name }

    /// Where a branch was pushed, when it is not the repository of the pull requests.
    func fork(of branch: Branch) -> ForgeRepository? {
        guard let target = forgeRemote?.repository, let remote = upstream(of: branch)?.remote,
              let source = ForgeRepository(address: remote.address),
              source.kind == target.kind, source.host == target.host, !source.isSame(as: target) else { return nil }
        return source
    }

    var forge: (any Forge)? {
        if let testForge { return testForge }
        return forgeRemote?.repository.signedInClient()
    }

    var isSignedIn: Bool { testForge != nil || forgeRemote.map { TokenStore.exists($0.repository.host) } ?? false }

    /// Without reading the token: views ask for it every time they are drawn.
    var forgeFeatures: ForgeFeatures? { forgeRemote?.repository.client(token: nil).features }

    var forgeName: String { forgeRemote?.repository.kind.rawValue ?? "GitHub" }

    /// Runs a request and reports its error. Returns whether it went well.
    private func attempt(describing: (String) -> String = { $0 }, _ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = describing(error.localizedDescription)
            return false
        }
    }

    // MARK: Pull requests

    func loadPullRequests(_ query: ItemQuery? = nil) async {
        guard let forge else { return }
        // Asked again, not another list: something may have changed.
        if query == nil { recentPulls.forget() }
        let generation = recentPulls.generation
        var query = query ?? pullQuery
        if query.page > 1, query == pullQuery { query.page = 1 }
        let isNextPage = query.page > 1
        pullRequestError = nil
        pullQuery = query
        isLoadingPulls = true
        defer { if pullQuery == query, recentPulls.generation == generation { isLoadingPulls = false } }
        if let page = recentPulls.page(for: query) { (pullRequests, hasMorePulls) = (page.items, page.hasMore) }
        do {
            let page = try await forge.pullRequests(query)
            recentPulls.keep(page, for: query, generation: generation)
            guard pullQuery == query, recentPulls.generation == generation else { return }
            isLoadingPulls = false
            if let other = recentPulls.missing(besides: query) {
                Task { if let page = try? await forge.pullRequests(other) { recentPulls.keep(page, for: other, generation: generation) } }
            }
            let known = Set(isNextPage ? pullRequests?.map(\.number) ?? [] : [])
            let new = page.items.filter { !known.contains($0.number) }
            pullRequests = isNextPage ? (pullRequests ?? []) + new : new
            hasMorePulls = page.hasMore
            if !isNextPage {
                // The ones on screen stay until the new ones arrive.
                let numbers = Set(new.prefix(15).map(\.number) + [review?.pullRequest?.number].compactMap { $0 })
                checks = checks.filter { numbers.contains($0.key) }
                unreadChecks.formIntersection(numbers)
            }
            await withTaskGroup(of: (Int, [CheckRun]?).self) { group in
                for pull in new.prefix(15) where pull.isOpen {
                    group.addTask { (pull.number, try? await forge.checks(for: pull)) }
                }
                for await (number, runs) in group {
                    checks[number] = runs
                    if runs == nil, !Task.isCancelled { unreadChecks.insert(number) } else { unreadChecks.remove(number) }
                }
            }
        } catch is CancellationError {
        } catch {
            guard pullQuery == query, recentPulls.generation == generation else { return }
            pullRequestError = error.localizedDescription
        }
    }

    func loadMorePullRequests() async {
        // The first page may still be on its way, with an older one on screen.
        while isLoadingPulls, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        var query = pullQuery
        query.page += 1
        await loadPullRequests(query)
    }

    /// Stays on the list when it is no longer there.
    func openPullRequest(_ number: Int) async {
        if !hasLoaded { await refresh() }
        // The window may be loading it too, and only the last one to start finishes.
        for _ in 0..<200 where !hasLoaded { try? await Task.sleep(for: .milliseconds(50)) }
        await setWorkspace(.pullRequests)
        if pullRequests?.contains(where: { $0.number == number }) != true { await loadPullRequests(ItemQuery()) }
        guard workspace == .pullRequests, let pull = pullRequests?.first(where: { $0.number == number }) else { return }
        await review(pull)
    }

    func review(_ pull: PullRequest) async {
        guard let (remote, repository) = forgeRemote else { return }
        let ref = switch repository.kind {
        case .gitHub: "refs/pull/\(pull.number)/head"
        case .gitLab: "refs/merge-requests/\(pull.number)/head"
        case .bitbucket: "refs/heads/\(pull.head.ref)"
        }
        if await perform(tr("Descargando #\(pull.number)"), {
            try await $0.fetchPullRequest(pull.number, ref: ref, address: pull.sourceAddress, base: pull.base.ref, from: remote.name)
        }) {
            await startReview(base: "\(remote.name)/\(pull.base.ref)", head: "refs/votkraken/pr/\(pull.number)", pullRequest: pull)
        }
    }

    func showLog(of check: CheckRun) async {
        guard let forge else { return }
        _ = await attempt {
            let log = try await forge.log(of: check)
            // The end is what explains a failure, and a huge text would freeze the window.
            commandOutput = CommandOutput(title: check.name, text: String(log.suffix(200_000)))
        }
    }

    func createPullRequest(title: String, body: String, base: String, draft: Bool) async -> PullRequest? {
        guard let forge, let branch = currentBranch else { return nil }
        var pull: PullRequest?
        _ = await attempt {
            pull = try await forge.createPullRequest(title: title, body: body, head: publishedName(of: branch), fork: fork(of: branch), base: base, draft: draft)
            await loadPullRequests()
        }
        return pull
    }

    // MARK: Conversation

    func submitReview(_ verdict: ReviewVerdict, body: String) async -> Bool {
        guard let forge, let review, let pull = review.pullRequest else { return false }
        return await attempt {
            try await forge.submitReview(pull, commit: review.headHash, verdict: verdict, body: body, comments: draft.comments) { id in
                await self.deleteComment(id, from: review.key)
            }
            await loadConversation(afterSending: true)
        }
    }

    /// After sending something, an error here must not look like the one of what was sent.
    func loadConversation(afterSending: Bool = false) async {
        guard let forge, let target = review, let number = target.pullRequest?.number else { return }
        _ = await attempt(describing: { afterSending ? tr("Se ha enviado, pero no se pudo actualizar la conversación: \($0)") : $0 }) {
            async let talk = forge.conversation(number)
            async let state = forge.mergeState(number)
            let loaded = try await (talk, state)
            guard review == target else { return }
            (conversation, mergeState) = loaded
        }
    }

    /// Without a comment to answer, writes on the general conversation.
    func publishComment(_ body: String, replyingTo comment: PublishedComment? = nil) async -> Bool {
        guard let forge, let number = review?.pullRequest?.number else { return false }
        return await attempt {
            if let comment {
                try await forge.reply(to: comment, in: number, body: body)
            } else {
                try await forge.comment(on: number, body: body)
            }
            await loadConversation(afterSending: true)
        }
    }

    func setResolved(_ resolved: Bool, _ comment: PublishedComment) async {
        guard let forge, let number = review?.pullRequest?.number else { return }
        _ = await attempt {
            try await forge.setResolved(resolved, comment, in: number)
            await loadConversation(afterSending: true)
        }
    }

    /// Changes the file on disk and leaves the commit to the user.
    func apply(_ suggestion: Suggestion, to path: String) async {
        guard let review else { return }
        guard status.headHash == review.headHash else {
            errorMessage = tr("Para aplicar sugerencias, cambia a la rama «\(review.headName)» y actualízala.")
            return
        }
        await perform(tr("Aplicando sugerencia")) { client in
            let reviewed = try await client.run("show", "\(review.headHash):\(path)")
            let current = try client.readFile(path)
            guard let old = String(data: reviewed, encoding: .utf8), let text = String(data: current, encoding: .utf8),
                  let new = suggestion.apply(to: text, reviewed: old) else {
                throw GitError(command: "", message: tr("El archivo ha cambiado y ya no se sabe dónde va la sugerencia."))
            }
            try client.overwrite(path, with: Data(new.utf8))
        }
    }

    func confirmMerge(_ method: MergeMethod) {
        guard let review, let pull = review.pullRequest else { return }
        confirmation = Confirmation(
            title: tr("¿Fusionar #\(pull.number) en \(pull.base.ref)?"),
            message: tr("Método: \(method.title). Se fusiona en \(forgeName), para todo el equipo."),
            button: tr("Fusionar")
        ) { await self.merge(review, method) }
    }

    /// Only the commit that was reviewed: the services refuse if the branch has moved on.
    @discardableResult
    func merge(_ target: ReviewTarget, _ method: MergeMethod) async -> Bool {
        guard let forge, let pull = target.pullRequest,
              await attempt({ try await forge.merge(pull.number, sha: target.headHash, method: method) }) else { return false }
        // After waiting for the checks, the user may be doing something else, and must not be taken away from it.
        let isWatching = review == target && workspace == .review
        if review == target { endReview() }
        if isWatching { await setWorkspace(.pullRequests) }
        await loadPullRequests()
        await fetch()
        // Another question may be waiting for an answer, and this one would take its place.
        if workspace == .pullRequests, confirmation == nil { offerCleanup(after: pull, merged: target.headHash) }
        return true
    }

    /// Offers to go back to the base branch and delete the merged one. Only when the local branch is exactly
    /// what was merged: after a squash git cannot tell, and later commits would be lost.
    func offerCleanup(after pull: PullRequest, merged hash: String) {
        let branches = references.branches
        guard let branch = branches.first(where: { $0.name == pull.head.ref }), branch.hash == hash,
              let base = branches.first(where: { $0.name == pull.base.ref }), base != branch,
              let upstream = base.upstream, !base.upstreamGone, branch.isCurrent || base.isCurrent, operation == nil else { return }
        confirmation = Confirmation(
            title: tr("Fusionada. ¿Terminar con «\(branch.name)»?"),
            message: tr("Se cambia a \(base.name), se actualiza y se elimina la rama local. La app no borra la de \(forgeName), pero el servicio puede hacerlo al fusionar."),
            button: tr("Actualizar \(base.name) y eliminar la rama")
        ) {
            // Without undo: it would go back to a branch that no longer exists.
            await self.perform(tr("Actualizando \(base.name)")) { client in
                if !base.isCurrent { try await client.switchTo(branch: base.name) }
                try await client.merge(upstream, mode: .fastForward)
                guard try await client.resolve(branch.name) == hash else { return }
                try await client.deleteBranch(branch.name)
            }
        }
    }

    // MARK: Issues

    func loadIssues(_ query: ItemQuery? = nil) async {
        guard let forge, forge.features.issues else { return }
        if query == nil { recentIssues.forget() }
        let generation = recentIssues.generation
        var query = query ?? issueQuery
        if query.page > 1, query == issueQuery { query.page = 1 }
        let isNextPage = query.page > 1
        issuesError = nil
        issueQuery = query
        isLoadingIssues = true
        defer { if issueQuery == query, recentIssues.generation == generation { isLoadingIssues = false } }
        if let page = recentIssues.page(for: query) { (issues, hasMoreIssues) = (page.items, page.hasMore) }
        do {
            var page = try await forge.issues(query)
            // GitHub counts pull requests as issues, and a whole page may have nothing else.
            for _ in 0..<10 where page.items.isEmpty && page.hasMore {
                guard issueQuery == query, recentIssues.generation == generation else { return }
                query.page += 1
                issueQuery = query
                page = try await forge.issues(query)
            }
            recentIssues.keep(page, for: query, generation: generation)
            guard issueQuery == query, recentIssues.generation == generation else { return }
            if let other = recentIssues.missing(besides: query) {
                Task { if let page = try? await forge.issues(other) { recentIssues.keep(page, for: other, generation: generation) } }
            }
            let known = Set(isNextPage ? issues?.map(\.number) ?? [] : [])
            let new = page.items.filter { !known.contains($0.number) }
            issues = isNextPage ? (issues ?? []) + new : new
            hasMoreIssues = page.hasMore
        } catch is CancellationError {
        } catch {
            guard issueQuery == query, recentIssues.generation == generation else { return }
            issuesError = error.localizedDescription
        }
    }

    func loadMoreIssues() async {
        while isLoadingIssues, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        var query = issueQuery
        query.page += 1
        await loadIssues(query)
    }

    func createIssue(title: String, body: String) async -> Bool {
        guard let forge else { return false }
        return await attempt {
            _ = try await forge.createIssue(title: title, body: body)
            await loadIssues()
        }
    }

    func comments(of issue: Issue) async throws -> [PublishedComment] {
        guard let forge else { return [] }
        return try await forge.comments(ofIssue: issue.number)
    }

    func comment(on issue: Issue, _ body: String) async -> Bool {
        guard let forge else { return false }
        return await attempt { try await forge.comment(onIssue: issue.number, body: body) }
    }

    func createBranch(for issue: Issue) async {
        if let branch = references.branches.first(where: { $0.name == issue.branchName }) {
            await checkout(branch)
        } else {
            await create(.branch(at: nil), named: issue.branchName)
        }
        if status.branch == issue.branchName { await setWorkspace(.graph) }
    }

    // MARK: Editing

    func loadChoices() async {
        guard let forge, knownLabels == nil || knownPeople == nil else { return }
        // Both need more permissions than reading; the rest of the screen works without them.
        async let labels = try? forge.labels()
        async let people = try? forge.people()
        knownLabels = await labels ?? knownLabels
        knownPeople = await people ?? knownPeople
    }

    func edit(_ item: ForgeItem, _ edit: ItemEdit) async {
        guard let forge else { return }
        _ = await attempt {
            try await forge.edit(item, edit)
            switch item {
            case .issue: await loadIssues()
            case .pullRequest: await loadPullRequests()
            }
        }
    }

    /// Asks first only where there is no way back.
    func setOpen(_ isOpen: Bool, _ pull: PullRequest) async {
        let item = ForgeItem.pullRequest(pull), edit = ItemEdit(isOpen: isOpen)
        guard !isOpen, forgeFeatures?.reopensPullRequests == false else { return await self.edit(item, edit) }
        confirmation = Confirmation(title: tr("¿Rechazar la pull request #\(pull.number)?"),
                                    message: tr("\(forgeName) no permite volver a abrirla. La rama se conserva."), button: tr("Rechazar")) {
            await self.edit(item, edit)
        }
    }

    // MARK: Stacked branches

    /// From the bottom to the top. Each pull request targets the branch below it.
    struct StackEntry: Identifiable {
        let branch: Branch
        let base: String
        let subject: String
        var pull: PullRequest?
        /// With its own name: one made from `origin/main` follows it until it is pushed.
        let isPushed: Bool
        var id: String { branch.name }
    }

    func stack() async -> [StackEntry] {
        guard let target = references.defaultBranch, let head = status.headHash, let repository = forgeRemote?.repository,
              let tips = try? await client.stack(from: head, base: references.ref(target), branches: references.branches) else { return [] }
        let remote = remotes.map(\.name).first { target.hasPrefix($0 + "/") }
        var base = remote.map { String(target.dropFirst($0.count + 1)) } ?? target
        return tips.map { branch, subject in
            defer { base = branch.name }
            let fork = fork(of: branch)
            let pull = pullRequests?.first { $0.isOpen && $0.head.ref == branch.name && (fork.map($0.isFrom(fork:)) ?? $0.isFrom(repository)) }
            let isPushed = branch.upstream != nil && !branch.upstreamGone && branch.ahead == 0 && publishedName(of: branch) == branch.name
            return StackEntry(branch: branch, base: base, subject: subject, pull: pull, isPushed: isPushed)
        }
    }

    func pushStack(_ entries: [StackEntry]) async {
        guard let remote = forgeRemote?.remote.name else { return }
        let names = entries.map(\.branch.name)
        await perform(tr("Push")) { try await $0.pushStack(names, to: remote) }
    }

    /// Creates what is missing and points each pull request to the branch below.
    func syncStack(_ entries: [StackEntry]) async -> Bool {
        guard let forge else { return false }
        return await attempt {
            for entry in entries {
                if let pull = entry.pull {
                    if pull.base.ref != entry.base { try await forge.edit(.pullRequest(pull), ItemEdit(base: entry.base)) }
                } else {
                    _ = try await forge.createPullRequest(title: entry.subject, body: "", head: entry.branch.name, fork: fork(of: entry.branch), base: entry.base, draft: false)
                }
            }
            await loadPullRequests(ItemQuery())
        }
    }
}

extension GitClient {
    /// Local branches between `base` and `head`, oldest first, with the subject of their last commit.
    func stack(from head: String, base: String, branches: [Branch]) async throws -> [(Branch, String)] {
        let commits = GitParser.commits(try await run("log", "-z", "--first-parent", "--reverse", "--format=\(GitParser.logFormat)", "\(base)..\(head)", "--"))
        return commits.compactMap { commit in
            // With two branches on one commit, the current one is the one being worked on.
            let here = branches.filter { $0.hash == commit.hash }
            return (here.first(where: \.isCurrent) ?? here.first).map { ($0, commit.subject) }
        }
    }

    /// All or none, and never over commits we have not seen.
    func pushStack(_ branches: [String], to remote: String) async throws {
        let targets = branches.map { "refs/heads/\($0):refs/heads/\($0)" }
        try await GitRunner.run(["push", "--progress", "--atomic", "--force-with-lease", "--force-if-includes", "-u", "--", remote] + targets,
                                in: root, onProgress: onProgress)
    }
}
