import Foundation

/// The graph: folded merges, filters and search.
extension RepositoryStore {
    // MARK: Folding merges

    func show(_ graph: GraphLayout, _ folded: MergeFolding.Result) {
        if foldedCounts != folded.counts { foldedCounts = folded.counts }
        foldOwners = folded.owners
        guard self.graph != graph else { return }
        self.graph = graph
        updateSearchResults()
    }

    /// Search looks inside folded merges, so it shows everything.
    private func layoutAgain() async {
        let loaded = commits, folded = (searchMatches == nil ? folding : MergeFolding()).apply(to: loaded, head: status.headHash)
        let graph = await Self.layout(folded.commits, status: status)
        if commits == loaded { show(graph, folded) }
    }

    func toggleFold(_ hash: String) async {
        folding.toggle(hash)
        await layoutAgain()
    }

    func setFoldsAllMerges(_ folds: Bool) async {
        folding = MergeFolding(foldsAll: folds)
        await layoutAgain()
    }

    /// Opens the merges that hide a commit.
    func unfold(toShow hash: String) async {
        for _ in 0..<50 {
            guard let owner = foldOwners[hash] else { return }
            await toggleFold(owner)
        }
    }

    // MARK: Graph filters

    func toggleHidden(_ ref: String) async {
        visibility.hidden.formSymmetricDifference([ref])
        visibility.solo.remove(ref)
        await saveVisibility()
    }

    func toggleSolo(_ ref: String) async {
        visibility.solo.formSymmetricDifference([ref])
        visibility.hidden.remove(ref)
        await saveVisibility()
    }

    func showAllRefs() async {
        visibility = RefVisibility()
        await saveVisibility()
    }

    private func saveVisibility() async {
        keepVisibility()
        await refresh()
    }

    func keepVisibility() {
        UserDefaults.standard.set(try? JSONEncoder().encode(visibility), forKey: "visibility:" + client.root.path)
    }

    func isShown(_ ref: String) -> Bool {
        visibility.solo.isEmpty ? !visibility.hidden.contains(ref) : visibility.solo.contains(ref)
    }

    // MARK: Search

    func search(_ text: String, scope: CommitSearchScope) async {
        guard !text.isEmpty else {
            guard searchMatches != nil else { return }
            searchMatches = nil
            searchResults = []
            if folding.isActive { await layoutAgain() }
            return
        }
        // Wait for a pause in typing.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            var matches = Set(try await client.search(text, scope: scope))
            if scope == .message {
                let prefix = text.lowercased()
                matches.formUnion(graph.rows.lazy.map(\.commit).filter {
                    $0.hash.hasPrefix(prefix) || $0.subject.localizedStandardContains(text)
                }.map(\.hash))
            }
            guard !Task.isCancelled else { return }
            searchMatches = matches
            if folding.isActive { await layoutAgain() }
            updateSearchResults()
            if let first = searchResults.first { await select(.commit(first)) }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updateSearchResults() {
        guard let searchMatches else { return }
        searchResults = graph.rows.map(\.id).filter(searchMatches.contains)
        searchPosition = 0
    }

    func moveSearch(by offset: Int) async {
        guard !searchResults.isEmpty else { return }
        searchPosition = (searchPosition + offset + searchResults.count) % searchResults.count
        await select(.commit(searchResults[searchPosition]))
    }

    func loadMore() async {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        limit += 1500
        await refresh()
    }

    nonisolated static func layout(_ commits: [Commit], status: WorkingTreeStatus) async -> GraphLayout {
        guard !status.isClean else { return GraphLayout(commits) }
        // With branches filtered out, HEAD may not be on screen; do not draw a line to nowhere.
        let head = status.headHash.flatMap { hash in commits.contains { $0.hash == hash } ? hash : nil }
        let wip = Commit(hash: Commit.wipHash, parents: head.map { [$0] } ?? [],
                         author: "", email: "", date: .distantPast, subject: "")
        return GraphLayout([wip] + commits)
    }

    static func labels(_ references: References) -> [String: [RefLabel]] {
        var result: [String: [RefLabel]] = [:]
        for branch in references.branches {
            result[branch.hash, default: []].append(
                RefLabel(name: branch.name, isLocal: true, isCurrent: branch.isCurrent))
        }
        for branch in references.remoteBranches {
            if let index = result[branch.hash]?.firstIndex(where: { $0.isLocal && $0.name == branch.name }) {
                result[branch.hash]![index].isRemote = true
            } else {
                result[branch.hash, default: []].append(RefLabel(name: branch.fullName, isRemote: true))
            }
        }
        for tag in references.tags {
            result[tag.hash, default: []].append(RefLabel(name: tag.name, isTag: true))
        }
        return result.mapValues { labels in
            labels.filter(\.isCurrent) + labels.filter { !$0.isCurrent }
        }
    }

    /// Keeps the selection valid after the repository changes underneath it.
    func reconcileSelection() async {
        // Two files of anywhere have nothing to do with the state of the repository.
        if case .files = selectedFile?.source { return }
        if workspace == .changes {
            if selection != .wip { await select(.wip) }
        } else if selection == nil || (selection == .wip && status.isClean) {
            if status.isClean, let head = status.headHash {
                await select(.commit(head))
            } else {
                await select(.wip)
            }
            return
        }
        guard selection == .wip, let current = selectedFile,
              current.source == .staged || current.source == .unstaged else { return }
        let files = current.source == .staged ? status.staged : status.unstaged
        if let file = files.first(where: { $0.path == current.file.path }) {
            let updated = FileSelection(file: file, source: current.source)
            if updated == current { await reloadDiff(reportingErrors: false) } else { await show(updated) }
        } else {
            let wasComparing = isComparing
            closeDiff()
            // Reviewing changes one after another: staging a file opens the next one.
            if workspace == .changes, !files.isEmpty {
                await show(FileSelection(file: files[min(filePosition, files.count - 1)], source: current.source))
                isComparing = wasComparing
            }
        }
    }
}
