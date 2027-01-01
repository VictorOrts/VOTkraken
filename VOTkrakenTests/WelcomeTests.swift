import AppKit
import Foundation
import SwiftUI
import Testing
@testable import VOTkraken

@MainActor @Suite(.serialized) final class WelcomeTests {
    let folder: URL
    let client: GitClient
    let suite = "votkraken.inicio.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot inicio \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder.appendingPathComponent("repo"))
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    @Test func summarySaysBranchAndChanges() async throws {
        let path = client.root.path
        try await GitRunner.run(["switch", "-c", "rama"], in: client.root)
        try await GitRunner.run(["commit", "--allow-empty", "-m", "Uno"], in: client.root)
        #expect(await RepositorySummary.read(path) == .ready(head: "rama", hasChanges: false))
        try Data("x".utf8).write(to: client.root.appendingPathComponent("nuevo.txt"))
        #expect(await RepositorySummary.read(path) == .ready(head: "rama", hasChanges: true))
        try await GitRunner.run(["switch", "--detach"], in: client.root)
        let hash = try await GitRunner.run(["rev-parse", "HEAD"], in: client.root).trimmedString
        #expect(await RepositorySummary.read(path) == .ready(head: String(hash.prefix(7)), hasChanges: true))
        #expect(await RepositorySummary.read(folder.appendingPathComponent("no").path) == .missing)
        #expect(await RepositorySummary.read(folder.path) == nil)
    }

    /// Reading the status can run programs that the repository brings.
    @Test func onlyReadsAcceptedRepositories() async throws {
        let path = client.root.path, gone = folder.appendingPathComponent("borrado").path
        defaults.set([path, gone], forKey: "recentRepositories")
        // Names are kept without links, such as the one of /private/var.
        func accept(_ paths: String...) { defaults.set(paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, forKey: RepositoryTrust.key) }
        accept(gone)
        let app = AppModel(defaults: defaults)
        await app.readSummaries()
        #expect(app.summaries == [gone: .missing])
        accept(gone, path)
        await app.readSummaries()
        #expect(app.summaries.count == 2)
    }

    @Test func fetchingAllSaysWhatIsMissing() async throws {
        let remote = folder.appendingPathComponent("remoto.git"), other = folder.appendingPathComponent("otra")
        func git(_ arguments: String..., in place: URL) async throws { try await GitRunner.run(arguments, in: place) }
        try await git("init", "--bare", "-b", "main", remote.path, in: folder)
        try await git("commit", "--allow-empty", "-m", "Uno", in: client.root)
        try await git("remote", "add", "origin", remote.path, in: client.root)
        try await git("push", "-u", "origin", "main", in: client.root)
        try await git("clone", remote.path, other.path, in: folder)
        try await git("-c", "user.name=Otra", "-c", "user.email=o@example.com", "commit", "--allow-empty", "-m", "Dos", in: other)
        try await git("push", in: other)
        try await git("commit", "--allow-empty", "-m", "Tres", in: client.root)

        let path = client.root.path, broken = try await ExtrasTests.makeRepository(folder.appendingPathComponent("roto")), stranger = other.path
        try await git("remote", "add", "origin", folder.appendingPathComponent("no existe").path, in: broken.root)
        defaults.set([path, broken.root.path].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, forKey: RepositoryTrust.key)
        let app = AppModel(defaults: defaults)
        await app.fetchAll([path, broken.root.path, stranger, folder.appendingPathComponent("borrado").path])
        #expect(app.summaries[path] == .ready(head: "main", hasChanges: false, ahead: 1, behind: 1))
        #expect(app.fetchFailures[path] == nil && app.fetchFailures[broken.root.path] != nil && app.fetching.isEmpty)
        // Nothing runs in one that was not accepted.
        #expect(app.summaries[stranger] == nil && app.fetchFailures[stranger] != nil)

        // With a tab of its own it goes through it.
        try await git("commit", "--allow-empty", "-m", "Cuatro", in: other)
        try await git("push", in: other)
        await app.open(client.root)
        app.selected?.stopWatching()
        await app.selected?.refresh()
        await app.fetchAll([path])
        #expect(app.selected?.currentBranch?.behind == 2 && app.summaries[path] == .ready(head: "main", hasChanges: false, ahead: 1, behind: 2))
    }

    @Test func remembersWhenEachOneWasOpened() async throws {
        let path = client.root.path
        defaults.set([path], forKey: RepositoryTrust.key)
        let app = AppModel(defaults: defaults)
        await app.open(client.root)
        app.selected?.stopWatching()
        let date = try #require(AppModel(defaults: defaults).lastOpened[path])
        #expect(abs(date.timeIntervalSinceNow) < 60)
        app.removeRecent(path)
        #expect(AppModel(defaults: defaults).lastOpened.isEmpty)
    }

    @Test func searchesByNameAndFolder() {
        #expect(WelcomeView.matches("/tmp/Proyectos/Gráfico", "grafico"))
        #expect(WelcomeView.matches("/tmp/Proyectos/Gráfico", "graf proy"))
        #expect(WelcomeView.matches("/tmp/Proyectos/Gráfico", ""))
        #expect(!WelcomeView.matches("/tmp/Proyectos/Gráfico", "motor"))
    }
}
