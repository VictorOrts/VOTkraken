import Foundation
import Testing
@testable import VOTkraken

@MainActor @Suite final class FolderComparisonTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot compare \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ path: String) throws {
        let file = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func kinds(_ comparison: FolderComparison) -> [String: ChangeKind?] {
        Dictionary(uniqueKeysWithValues: comparison.entries.map { ($0.path, $0.kind) })
    }

    @Test func comparesTwoFolders() async throws {
        // Inside a repository, but not the repository: both are read as they are in the disk.
        for (path, text) in ["a/igual": "x", "a/distinto": "uno", "a/solo/izquierda": "", "b/igual": "x", "b/distinto": "dos", "b/ñandú": "n"] { try write(text, path) }
        let left = folder.appendingPathComponent("a"), right = folder.appendingPathComponent("b")
        let comparison = try await FolderComparison.compare(left, right)
        #expect(kinds(comparison) == ["igual": nil, "distinto": .modified, "solo/izquierda": .deleted, "ñandú": .added])
        #expect(comparison.count(nil) == 1)
        let missing = try #require(comparison.entries.first { $0.kind == .added })
        #expect(comparison.selection(of: missing).source == .files(left: URL(fileURLWithPath: "/dev/null"), right: right.appendingPathComponent("ñandú")))
        // A file that is only on one side can be read as a comparison too.
        let (_, whole) = try await client.wholeDiff(comparison.selection(of: missing), ignoresWhitespace: false)
        #expect(whole.right.map(\.text) == ["n"])
        #expect(whole.left.isEmpty)
        await #expect(throws: (any Error).self) { try await FolderComparison.compare(left, folder.appendingPathComponent("no existe")) }
    }

    @Test func comparesTwoBranches() async throws {
        let main = try await client.run("branch", "--show-current").trimmedString
        try write("igual\n", "igual.txt")
        try write((1...20).map { "línea \($0)\n" }.joined(), "viejo.txt")
        try write("se va\n", "fuera.txt")
        _ = try await client.run("add", "-A")
        _ = try await client.run("commit", "-m", "Base")
        _ = try await client.run("switch", "-c", "otra")
        _ = try await client.run("mv", "viejo.txt", "nuevo.txt")
        _ = try await client.run("rm", "fuera.txt")
        _ = try await client.run("commit", "-m", "Otra")
        let comparison = try await client.compareTrees(main, "otra"), found = kinds(comparison)
        #expect(found["igual.txt"] == .some(nil))
        #expect(found["nuevo.txt"] == .renamed)
        #expect(found["fuera.txt"] == .deleted)
        #expect(comparison.names == (main, "otra"))
        #expect(comparison.entries.first { $0.path == "nuevo.txt" }?.originalPath == "viejo.txt")
    }
}
