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
