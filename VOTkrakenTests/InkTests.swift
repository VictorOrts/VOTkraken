import Foundation
import Testing
@testable import VOTkraken

@MainActor @Suite final class InkTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot ink \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func commit(_ text: String?, _ name: String, _ message: String) async throws {
        let file = folder.appendingPathComponent(name)
        if let text { try Data(text.utf8).write(to: file) } else { try FileManager.default.removeItem(at: file) }
        _ = try await client.run("add", "-A")
        _ = try await client.run("commit", "-m", message)
    }

    @Test func followsAFileThroughRenamesAndMerges() async throws {
        let main = try await client.run("branch", "--show-current").trimmedString
        try await commit("uno\ndos\ntres\n", "a.txt", "Nace")
        _ = try await client.run("mv", "a.txt", "b.txt")
        _ = try await client.run("commit", "-m", "Se llama b")
        _ = try await client.run("switch", "-c", "otra")
        try await commit("uno\ndos\ntres\ncuatro\n", "b.txt", "En otra rama")
        _ = try await client.run("switch", main)
        _ = try await client.run("merge", "--no-ff", "-m", "Fusión", "otra")
        try Data("uno\ndos\ntres\ncuatro\ncinco\n".utf8).write(to: folder.appendingPathComponent("b.txt"))

        let moments = try await client.inkMoments(of: InkTarget(path: "b.txt", hash: nil))
        #expect(moments.map { $0.commit?.subject } == ["Nace", "Se llama b", "Fusión", nil])
        #expect(moments.map(\.path) == ["a.txt", "b.txt", "b.txt", "b.txt"])
        var versions: [InkVersion] = [], previous: [BlameLine]?
        for moment in moments {
            let lines = try await client.inkLines(moment)
            versions.append(InkVersion(lines, previous: previous))
            previous = lines
        }
        // A merge shows what it brought, though another commit wrote it.
        #expect(versions.map(\.fresh) == [[], [], [4], [5]])
        #expect(versions.last?.lines.last?.isUncommitted == true)
        // From an earlier commit, only what had happened by then.
        let first = try #require(moments[0].commit?.hash)
        #expect(try await client.inkMoments(of: InkTarget(path: "a.txt", hash: first)).count == 1)
    }

    @Test func knowsWhenAFileIsGone() async throws {
        try await commit("uno\n", "c.txt", "Nace")
        try await commit(nil, "c.txt", "Se va")
        let moments = try await client.inkMoments(of: InkTarget(path: "c.txt", hash: "HEAD"))
        #expect(moments.map(\.isDeleted) == [false, true])
        #expect(try await client.inkLines(moments[1]).isEmpty)
        #expect(try await client.inkMoments(of: InkTarget(path: "nunca.txt", hash: nil)).isEmpty)
    }
}
