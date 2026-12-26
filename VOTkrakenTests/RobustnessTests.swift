import Foundation
import Testing
@testable import VOTkraken

@Suite struct RobustnessTests {
    private let shell = URL(fileURLWithPath: "/bin/sh")

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("robust-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func repository() async throws -> GitClient {
        let folder = try folder()
        try await GitRunner.run(["init"], in: folder)
        let client = try await GitClient.open(folder)
        try await client.setIdentity(GitIdentity(name: "Ana", email: "ana@example.com"))
        return client
    }

    /// With one blocked thread per pipe, the system ran out of them and nothing ever finished.
    @Test(.timeLimit(.minutes(1))) func manyCommandsAtOnceAllFinish() async throws {
        let place = try folder()
        let total = try await withThrowingTaskGroup(of: Int.self) { group in
            for index in 0..<200 {
                group.addTask {
                    try await GitRunner.run(["-c", "sleep 0.02; cat; echo \(index) >&2"], in: place, input: Data("hola".utf8), tool: shell).count
                }
            }
            return try await group.reduce(0, +)
        }
        #expect(total == 800)
    }

    @Test func bigInputAndOutputTravelAtTheSameTime() async throws {
        let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        #expect(try await GitRunner.run(["-c", "cat"], in: folder(), input: data, tool: shell) == data)
    }

    @Test func aProgramThatIgnoresItsInputIsNotAnError() async throws {
        let output = try await GitRunner.run(["-c", "exec 0<&-; echo listo"], in: folder(), input: Data(count: 2_000_000), tool: shell)
        #expect(output.trimmedString == "listo")
    }

    /// A hook may leave a server running that inherits the pipes.
    @Test func doesNotWaitForProgramsLeftInTheBackground() async throws {
        let start = ContinuousClock.now
        let output = try await GitRunner.run(["-c", "sleep 8 & echo listo"], in: folder(), tool: shell)
        #expect(output.trimmedString == "listo")
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func stopsAtTheOutputLimit() async throws {
        #expect(try await GitRunner.run(["-c", "yes"], in: folder(), outputLimit: 100_000, tool: shell).count == 100_000)
    }

    @Test func cancellingStopsTheProgram() async throws {
        let place = try folder(), start = ContinuousClock.now
        let task = Task { try await GitRunner.run(["-c", "exec sleep 20"], in: place, tool: shell) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func theGateForgetsCancelledTasks() async throws {
        let gate = Gate(1)
        try await gate.enter()
        let waiting = Task { try await gate.enter() }
        let next = Task { try await gate.enter() }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        gate.leave()
        try await next.value
        gate.leave()
        try await gate.enter()
    }

    /// Their names together are longer than any command line can be.
    @Test func stagesAndUnstagesThousandsOfFiles() async throws {
        let client = try await repository()
        defer { try? FileManager.default.removeItem(at: client.root) }
        let name = String(repeating: "nombre largo [*] ", count: 11)
        for index in 0..<7000 { try Data("x".utf8).write(to: client.root.appendingPathComponent("\(name)\(index)")) }
        try await client.stage(client.status().unstaged)
        let staged = try await client.status().staged
        #expect(staged.count == 7000)
        try await client.unstage(staged, hasHead: false)
        #expect(try await client.status().staged.isEmpty)
    }

    @MainActor @Test func aNewSelectionReplacesTheOneBeingRead() async throws {
        let client = try await repository()
        for index in 0..<12 { try await client.run("commit", "--allow-empty", "-m", "Commit \(index)\n\nCuerpo \(index)") }
        let store = RepositoryStore(client: client)
        await store.refresh()
        let tasks = store.commits.map { commit in Task { await store.select(.commit(commit.hash)) } }
        for task in tasks { await task.value }
        #expect(store.detail?.commit.hash == store.commits.last?.hash)
        #expect(store.detail?.message == "Commit 0\n\nCuerpo 0")
        #expect(store.errorMessage == nil)
    }

    @MainActor @Test func quietRefreshesStillSeeNewCommits() async throws {
        let client = try await repository()
        try await client.run("commit", "--allow-empty", "-m", "Uno")
        let store = RepositoryStore(client: client)
        for _ in 0..<3 { await store.refresh(reportingErrors: false) }
        try await client.run("commit", "--allow-empty", "-m", "Dos")
        await store.refresh(reportingErrors: false)
        #expect(store.commits.map(\.subject) == ["Dos", "Uno"])
        try await client.run("switch", "-q", "--detach", "HEAD~1")
        try await client.run("commit", "--allow-empty", "-m", "Suelto")
        await store.refresh(reportingErrors: false)
        #expect(store.commits.contains { $0.subject == "Suelto" })
    }

    /// The quick look for bytes must not miss anything the patterns catch.
    @Test func everyKindOfSecretIsStillFound() {
        let long = String(repeating: "Ab1", count: 14)
        // In pieces, so that no scanner takes this file for a leak.
        let parts: [(String, String)] = [
            ("-----BEGIN RSA ", "PRIVATE KEY-----"), ("AK", "IA" + String(repeating: "A", count: 16)),
            ("AS", "IA" + String(repeating: "7", count: 16)), ("github", "_pat_" + long), ("gl", "pat-" + long.prefix(20)),
            ("s", "k-" + long), ("xo", "xb-" + long), ("AI", "za" + long.prefix(35)), ("gh", "p_" + long.prefix(36)),
            ("gh", "o_" + long.prefix(36)), ("gh", "u_" + long.prefix(36)), ("gh", "s_" + long.prefix(36)), ("gh", "r_" + long.prefix(36)),
        ]
        let secrets: [String] = parts.map { $0.0 + $0.1 }
        for secret in secrets { #expect(StagingRisk.secret(in: Data("clave = \(secret)\n".utf8)) != nil, "\(secret.prefix(6))") }
        #expect(StagingRisk.secret(in: Data("let task-list = \"nada\"".utf8)) == nil)
    }

    @Test func anUnreadableSavedFileIsKept() throws {
        let file = try folder().appendingPathComponent("notas.json")
        try Data("{roto".utf8).write(to: file)
        #expect((SavedFile.load(file) as [String: String]?) == nil)
        try SavedFile.save(["a": "b"], to: file)
        #expect(SavedFile.load(file) == ["a": "b"])
        #expect(try Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("notas.unreadable.json")) == Data("{roto".utf8))
    }
}
