import Foundation
import Testing
@testable import VOTkraken

@MainActor @Suite final class WorkshopTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot workshop \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }

    @discardableResult
    private func commit(_ message: String) async throws -> String {
        _ = try await client.run("add", "-A")
        _ = try await client.run("commit", "--author", "Ana <ana@example.com>", "--date", "2020-01-02T03:04:05+0200", "-m", message)
        return try await git("rev-parse", "HEAD")
    }

    private func git(_ arguments: String...) async throws -> String { try await GitRunner.run(arguments, in: folder).trimmedString }

    @Test func splitsACommitWithoutLosingAByte() async throws {
        // Windows line endings and no newline at the end: what usually breaks.
        let lines = (1...30).map { "línea \($0)" }
        try write(lines.joined(separator: "\r\n"), "f.txt")
        try write("se va\n", "fuera.txt")
        try write((1...20).map { "x\($0)\n" }.joined(), "nombre.txt")
        try await commit("Base")
        var changed = lines
        changed[1] = "dos"; changed[14] = "quince"; changed[29] = "treinta"
        try write(changed.joined(separator: "\r\n"), "f.txt")
        try write("nuevo\n", "ñ nuevo.txt")
        try FileManager.default.removeItem(at: folder.appendingPathComponent("fuera.txt"))
        _ = try await client.run("mv", "nombre.txt", "otro.txt")
        let hash = try await commit("Muchas cosas")
        try write("fin\n", "fin.txt")
        try await commit("Después")
        _ = try await client.run("branch", "marca", hash)
        let tree = try await git("rev-parse", "HEAD^{tree}")

        var steps = try await client.rebaseSteps(from: hash)
        let original = steps
        let files = try await client.splitFiles(of: steps[0].commit)
        #expect(Dictionary(uniqueKeysWithValues: files.map { ($0.id, $0.pieces) }) == ["f.txt": 3, "ñ nuevo.txt": 1, "fuera.txt": 1, "otro.txt": 1])
        let halves = try await client.split(steps[0], files: files, first: ["f.txt": [0, 2], "fuera.txt": [0], "otro.txt": [0]], messages: ("Primera", "Segunda\n\nCon cuerpo"))
        // Nothing has moved yet.
        #expect(try await git("status", "--porcelain").isEmpty)
        #expect(try await git("rev-parse", "HEAD~1") == hash)
        #expect(halves.map(\.origin) == [hash, hash])

        steps.replaceSubrange(0...0, with: halves)
        #expect(try await client.forecast(steps, originalFirst: original[0].commit) == .clean(keepsFiles: true))
        #expect(RebaseResult.of(steps, original: original).map(\.title) == ["Primera", "Segunda", "Después"])
        UserDefaults.standard.set(true, forKey: GitClient.updateRefsKey)
        defer { UserDefaults.standard.removeObject(forKey: GitClient.updateRefsKey) }
        try await client.rebaseInteractively(steps, originalFirst: original[0].commit)
        #expect(try await git("log", "-n", "4", "--format=%s") == "Después\nSegunda\nPrimera\nBase")
        #expect(try await git("rev-parse", "HEAD^{tree}") == tree)
        #expect(try await git("log", "-1", "--format=%an %ae %aI", "HEAD~2") == "Ana ana@example.com 2020-01-02T03:04:05+02:00")
        var half = lines
        half[1] = "dos"; half[29] = "treinta"
        #expect(try await client.run("cat-file", "blob", "HEAD~2:f.txt") == Data(half.joined(separator: "\r\n").utf8))
        #expect(try await git("-c", "core.quotepath=off", "show", "--format=", "--name-only", "-M", "HEAD~1") == "f.txt\nñ nuevo.txt")
        // The branch along the way goes with the second half.
        let moved = try await git("rev-parse", "marca"), second = try await git("rev-parse", "HEAD~1")
        #expect(moved == second)
        #expect(try await git("status", "--porcelain").isEmpty)
    }

    @Test func splitsTheFirstCommitAndRefusesEmptyHalves() async throws {
        try write("a\n", "a.txt")
        try write("b\n", "b.txt")
        let hash = try await commit("Las dos")
        var steps = try await client.rebaseSteps(from: hash)
        let step = steps[0], files = try await client.splitFiles(of: step.commit)
        await #expect(throws: GitError.self) { try await client.split(step, files: files, first: [:], messages: ("x", "y")) }
        await #expect(throws: GitError.self) { try await client.split(step, files: files, first: ["a.txt": [0], "b.txt": [0]], messages: ("x", "y")) }
        steps = try await client.split(step, files: files, first: ["a.txt": [0]], messages: ("A", "B"))
        #expect(try await client.forecast(steps, originalFirst: step.commit) == .clean(keepsFiles: true))
        try await client.rebaseInteractively(steps, originalFirst: step.commit)
        #expect(try await git("log", "--format=%s") == "B\nA")
        #expect(try await git("ls-tree", "--name-only", "HEAD~1") == "a.txt")
    }

    @Test func foreseesConflictsAndLosses() async throws {
        try write("1\n", "f.txt")
        try await commit("Uno")
        try write("2\n", "f.txt")
        let second = try await commit("Dos")
        try write("3\n", "f.txt")
        try await commit("Tres")
        try write("x\n", "x.txt")
        try await commit("Aparte")
        let original = try await client.rebaseSteps(from: second)
        var steps = original
        steps[0].action = .drop
        guard case .conflict(let conflict)? = try await client.forecast(steps, originalFirst: original[0].commit) else { Issue.record("Sin conflicto"); return }
        #expect(conflict.commit.subject == "Tres")
        #expect(conflict.files == ["f.txt"])
        steps = original
        steps[2].action = .drop
        #expect(try await client.forecast(steps, originalFirst: original[0].commit) == .clean(keepsFiles: false))
        steps = original
        steps[1].action = .squash
        #expect(try await client.forecast(steps, originalFirst: original[0].commit) == .clean(keepsFiles: true))
        let result = RebaseResult.of(steps, original: original)
        #expect(result.map(\.parts.count) == [2, 1])
        #expect(result.allSatisfy { !$0.isUntouched })
        #expect(RebaseResult.of(original, original: original).allSatisfy { $0.isUntouched })
    }
}
