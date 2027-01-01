import AppKit
import Foundation
import SwiftUI
import Testing
@testable import VOTkraken

struct InterfaceTests {
    @Test func splitsAndJoinsCommitMessages() {
        #expect(CommitText("Título").body.isEmpty)
        let text = CommitText("Título\n\nUna línea\n\nOtra")
        #expect(text.title == "Título" && text.body == "Una línea\n\nOtra")
        #expect(text.message == "Título\n\nUna línea\n\nOtra")
        // Without the blank line git expects, nothing is lost.
        #expect(CommitText("Título\nseguida").body == "seguida")
        #expect(CommitText("Título\r\n\r\nUna línea\r\n\r\nOtra") == text)
        // The description can be written first.
        var late = CommitText("")
        late.body = "Detalle"
        #expect(CommitText(late.message) == late)
    }

    @Test func showsFilesInFolders() {
        let paths = ["App/Views/List/a.swift", "App/Views/List/b.swift", "README.md", "Tests/t.swift"]
        let rows = FileListRow.tree(paths, closed: ["Tests/"])
        #expect(rows.map(\.name) == ["App/Views/List", "a.swift", "b.swift", "Tests", "README.md"])
        #expect(rows.map(\.depth) == [0, 1, 1, 0, 0])
        #expect(rows.filter { !$0.isFolder }.map(\.id) == ["App/Views/List/a.swift", "App/Views/List/b.swift", "README.md"])
    }

    /// Removing a row whose text field is still on screen used to close the app.
    @MainActor @Test func removedRowsKeepTheirLastValue() {
        final class Box { var commands = [CustomCommand(name: "a"), CustomCommand(name: "b")] }
        let box = Box()
        let list = Binding { box.commands } set: { box.commands = $0 }
        let last = list.row(box.commands[1])
        last.wrappedValue.name = "c"
        #expect(box.commands.map(\.name) == ["a", "c"])
        box.commands.removeLast()
        #expect(last.wrappedValue.name == "b")
        last.wrappedValue.name = "d"
        #expect(box.commands.map(\.name) == ["a"])
    }

    /// With many authors the app closed, and with few the menu was empty.
    @Test func explainsTheProgressOfGit() {
        #expect(GitProgress.text("Receiving objects:  26% (1/4), 1.20 GiB | 9 MiB/s") == tr("Recibiendo objetos") + ": 26% (1/4), 1.20 GiB | 9 MiB/s")
        #expect(GitProgress.text("remote: Counting objects: 100% (4/4), done.") == tr("Contando objetos") + ": 100% (4/4)")
        #expect(GitProgress.text("Algo nuevo de git") == "Algo nuevo de git")
    }

    @Test func groupsFilesByEveryFolderAbove() {
        let files = ["a/b/1", "a/2", "ab/3", "4"].map { FileSelection(file: FileChange(path: $0, kind: .modified), source: .unstaged) }
        let folders = FileList.byFolder(files).mapValues { $0.map(\.file.path) }
        #expect(folders == ["a/": ["a/b/1", "a/2"], "a/b/": ["a/b/1"], "ab/": ["ab/3"]])
    }

    @Test func offersEachAuthorOnce() {
        func commit(_ author: Int, _ hash: String = "a") -> Commit {
            Commit(hash: hash, parents: [], author: "P\(author)", email: "p\(author)@e.com", date: .now, subject: "")
        }
        // As the graph gives them: lazily, and with the uncommitted changes first.
        let few = [commit(9, Commit.wipHash), commit(1), commit(2), commit(1), commit(3)]
        #expect(Commit.authors(of: few.lazy.map { $0 }, limit: 15) == ["P1 <p1@e.com>", "P2 <p2@e.com>", "P3 <p3@e.com>"])
        let many = (0..<1500).map { commit($0 / 2 % 100) }
        #expect(Commit.authors(of: many.lazy.map { $0 }, limit: 15) == (0..<15).map { "P\($0) <p\($0)@e.com>" })
    }

    /// The bar with git's progress never came out, however long the command took.
    @MainActor @Test func showsTheProgressOfLongCommands() async throws {
        let store = RepositoryStore(client: GitClient(root: FileManager.default.temporaryDirectory))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Inside a stack, as in the window: on its own it did come out.
        let bar = NSHostingView(rootView: VStack(spacing: 0) {
            ActivityBar(store: store, activity: "Fetch")
            Color.clear.frame(height: 10)
        })
        window.contentView = bar
        window.orderBack(nil)
        defer { window.close() }
        // Not at once, so that quick commands do not make it flicker.
        #expect(bar.fittingSize.height == 10)
        for _ in 0..<50 where bar.fittingSize.height == 10 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(bar.fittingSize.height == 44)
    }

    @Test func countsChangesByKind() {
        let kinds: [ChangeKind] = [.modified, .untracked, .added, .deleted, .typeChanged]
        let counts = ChangeSummary.counts(kinds.enumerated().map { FileChange(path: "\($0.offset)", kind: $0.element) })
        #expect(counts.map(\.kind) == [.modified, .added, .deleted])
        #expect(counts.map(\.count) == [2, 2, 1])
    }

    @Test func onlyOffersTheDiffToolsOfThisMac() {
        #expect(ExternalApp.diffTools(chosen: "") { _ in false }.map(\.id) == [ExternalApp.ownDiffTool, ""])
        #expect(ExternalApp.diffTools(chosen: "bc") { $0 == "opendiff" }.map(\.id) == [ExternalApp.ownDiffTool, "opendiff", "bc", ""])
        #expect(ExternalApp.diffTools(chosen: "bc") { _ in true }.count == 6)
        #expect(!ExternalApp.hasDiffTool("otra"))
    }

    @Test func recentDatesAreRelative() {
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        #expect(ShortDate.text(old).contains("2020") && !ShortDate.text(old).contains(":"))
        #expect(ShortDate.text(.now).contains(":") && !ShortDate.text(.now).contains("\(Calendar.current.component(.year, from: .now))"))
    }

    @Test func findsOutWhetherGitWorks() {
        // Apple's shim is always there; what counts is the git behind it.
        #expect(!GitSetup.isReady(git: "/usr/bin/git") { $0 == "/usr/bin/git" })
        #expect(GitSetup.isReady(git: "/usr/bin/git") { $0 == "/Library/Developer/CommandLineTools/usr/bin/git" })
        #expect(GitSetup.isReady(git: "/opt/homebrew/bin/git") { $0 == "/opt/homebrew/bin/git" })
        #expect(GitSetup.homebrew { $0 == "/usr/local/bin/brew" }?.path == "/usr/local/bin/brew")
        #expect(GitSetup.homebrew { _ in false } == nil)
    }

    @Test func installsWithHomebrewAndReportsFailures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vot brew \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Stands in for Homebrew: nothing is installed.
        func fake(_ script: String) throws -> URL {
            let file = folder.appendingPathComponent("brew \(UUID().uuidString)")
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return file
        }
        let lines = Lines()
        try await GitSetup.install(with: try fake("echo \"==> $1 $2\"")) { lines.add($0) }
        #expect(lines.all == ["==> install git"])
        await #expect(throws: GitError.self) { try await GitSetup.install(with: try fake("echo 'Error: sin red' >&2; exit 1")) { _ in } }
    }

    @Test func homebrewScriptIsValid() async throws {
        try await GitRunner.run(["-n"], in: FileManager.default.temporaryDirectory, input: Data(GitSetup.homebrewScript.utf8), tool: URL(fileURLWithPath: "/bin/bash"))
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
    }

    @Test func aTagIsNotHiddenBehindTheBranch() {
        let main = RefLabel(name: "main", isLocal: true, isCurrent: true), other = RefLabel(name: "otra", isLocal: true)
        let first = RefLabel(name: "v1.0", isTag: true), second = RefLabel(name: "v1.1", isTag: true)
        #expect(RefLabel.split([]).shown.isEmpty)
        #expect(RefLabel.split([main, other, first, second]) == ([main, first], [other, second]))
        #expect(RefLabel.split([first, second]) == ([first], [second]))
        #expect(RefLabel.split([main, other]) == ([main], [other]))
    }

    @Test func theNewestVersionComesFirst() {
        let names = ["v1.0", "antigua", "v1.10", "v1.9", "v1.10-beta.2", "v1.10-beta.10", "release/0.9", "v2", "1.0.1rc1", "Copia"]
        let expected = ["v2", "v1.10", "v1.10-beta.10", "v1.10-beta.2", "v1.9", "1.0.1rc1", "v1.0", "release/0.9", "antigua", "Copia"]
        #expect(Tag.newestFirst(names.map { Tag(name: $0, hash: "a") }).map(\.name) == expected)
    }

    @Test func theMessageKeepsItsRoomInTheGraph() {
        let all = GraphColumns(showsAuthor: true, showsDate: true, showsHash: true)
        #expect(all.fitting(620) == all)
        #expect(all.fitting(619) == GraphColumns(showsAuthor: false, showsDate: true, showsHash: true))
        #expect(all.fitting(450) == GraphColumns(showsAuthor: false, showsDate: true, showsHash: false))
        #expect(all.fitting(200) == GraphColumns(showsAuthor: false, showsDate: false, showsHash: false))
        // What the user hid stays hidden.
        #expect(GraphColumns(showsAuthor: false, showsDate: false, showsHash: true).fitting(900).showsAuthor == false)
    }

    @Test func coauthorsAreNotPartOfTheText() {
        let text = CommitText("Título\n\nPor qué.\n\nCo-Authored-By: Ana Gil <ana@example.com>\nCo-authored-by: Luis <l@example.com>\n")
        #expect(text.credits.body == "Por qué." && text.credits.coauthors == ["Ana Gil", "Luis"])
        #expect(CommitText("Título\n\nCo-authored-by: Ana <a@example.com>").credits.body.isEmpty)
        // Only at the end; other trailers stay.
        let other = CommitText("Título\n\nCo-authored-by: a secas\n\nSigned-off-by: Ana")
        #expect(other.credits.body == other.body && other.credits.coauthors.isEmpty)
    }
}
