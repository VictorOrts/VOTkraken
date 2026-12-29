import Foundation

/// What each screen of the repository shows.
extension RepositoryStore {
    // MARK: Workspaces

    func setWorkspace(_ workspace: Workspace) async {
        closeDiff()
        folders = nil
        self.workspace = workspace
        switch workspace {
        case .changes:
            await select(.wip)
            if let file = status.unstaged.first(where: { $0.kind == .conflicted }) ?? status.unstaged.first { await show(FileSelection(file: file, source: .unstaged)) }
            else if let file = status.staged.first { await show(FileSelection(file: file, source: .staged)) }
        case .graph:
            if selection == .wip, let head = status.headHash { await select(.commit(head)) }
        case .codemap:
            // The previous map stays on screen while a newer one is made.
            if codemap == nil || codemapDate.timeIntervalSinceNow < -30 { await buildCodemap() }
        case .review: break
        case .pullRequests: if pullRequests == nil { await loadPullRequests() }
        case .issues: if issues == nil { await loadIssues() }
        }
    }

    func setWorkspaceOnly(_ workspace: Workspace) { self.workspace = workspace }

    func showInGraph(_ hash: String) async {
        folders = nil
        ink = nil
        setWorkspaceOnly(.graph)
        await select(.commit(hash))
    }

    func buildCodemap() async {
        guard !isBuildingCodemap else { return }
        isBuildingCodemap = true
        defer { isBuildingCodemap = false }
        do {
            let directory = try await client.gitDirectory()
            codemapNotes = CodemapNotes.load(directory)
            codemapGuides = CodemapGuides.load(directory)
            codemap = try await Codemap.build(client)
            codemapDate = .now
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func editCodemapGuides(_ change: (inout CodemapGuides) -> Void) async {
        change(&codemapGuides)
        do {
            try codemapGuides.save(in: try await client.gitDirectory())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setCodemapNote(_ note: String, for path: String) async {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        codemapNotes[path] = text.isEmpty ? nil : text
        do {
            try CodemapNotes.save(codemapNotes, in: try await client.gitDirectory())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Review

    /// Compares with the point where the branches split, or with `base` itself when direct.
    func startReview(base: String, head: String, pullRequest: PullRequest? = nil, isDirect: Bool = false) async {
        do {
            let headHash = try await client.resolve(references.ref(head)), baseName = references.ref(base)
            let mergeBase = if isDirect {
                try await client.resolve(baseName)
            } else if let pullRequest {
                try await client.start(of: headHash, in: baseName, known: pullRequest.base.sha)
            } else {
                try await client.mergeBase(baseName, headHash)
            }
            let files = try await client.changedFiles(from: mergeBase, to: headHash)
            let directory = try await client.gitDirectory()
            func short(_ name: String) -> String { name.count >= 40 && name.allSatisfy(\.isHexDigit) ? String(name.prefix(7)) : name }
            let title = isDirect ? "\(short(base)) → \(short(head))" : head
            let target = ReviewTarget(title: pullRequest.map { "#\($0.number) \($0.title)" } ?? title,
                                      baseName: short(base), headName: pullRequest?.head.ref ?? short(head),
                                      mergeBase: mergeBase, headHash: headHash, pullRequest: pullRequest)
            var draft = ReviewStorage.load(directory)[target.key] ?? ReviewDraft()
            if draft.viewedHash != headHash {
                draft.viewed = []
                draft.viewedHash = headHash
            }
            closeDiff()
            gitDirectory = directory
            review = target
            reviewFiles = files
            self.draft = draft
            conversation = nil
            mergeState = nil
            workspace = .review
            if pullRequest != nil { await loadConversation() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func endReview() {
        closeDiff()
        review = nil
        reviewFiles = []
        draft = ReviewDraft()
        conversation = nil
        mergeState = nil
    }

    func addComment(_ body: String, path: String, line: Int, side: ReviewComment.Side, otherLine: Int? = nil) {
        draft.comments.append(ReviewComment(path: path, line: line, side: side, body: body, otherLine: otherLine,
                                            oldPath: reviewFiles.first { $0.path == path }?.originalPath))
        saveDraft()
    }

    func deleteComment(_ id: UUID) {
        draft.comments.removeAll { $0.id == id }
        saveDraft()
    }

    /// From the review it belongs to: another one may be on screen by the time it has been sent.
    func deleteComment(_ id: UUID, from key: String) {
        guard review?.key != key else { return deleteComment(id) }
        guard let gitDirectory, var other = ReviewStorage.load(gitDirectory)[key] else { return }
        other.comments.removeAll { $0.id == id }
        do { try ReviewStorage.save(other, key: key, in: gitDirectory) } catch { errorMessage = error.localizedDescription }
    }

    func toggleViewed(_ path: String) {
        draft.viewed.formSymmetricDifference([path])
        saveDraft()
    }

    func saveDraft() {
        guard let review, let gitDirectory else { return }
        do {
            try ReviewStorage.save(draft, key: review.key, in: gitDirectory)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
