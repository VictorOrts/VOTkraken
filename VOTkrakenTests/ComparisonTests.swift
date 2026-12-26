import Foundation
import Testing
@testable import VOTkraken

@MainActor @Suite final class ComparisonTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot compare \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Commits the first text and leaves the second one in the folder.
    private func compare(_ old: String, _ new: String) async throws -> (selection: FileSelection, diff: FileDiff, comparison: Comparison) {
        let file = folder.appendingPathComponent("f.swift")
        try Data(old.utf8).write(to: file)
        _ = try await client.run("add", "-A")
        _ = try await client.run("commit", "-m", "f")
        try Data(new.utf8).write(to: file)
        let selection = FileSelection(file: FileChange(path: "f.swift", kind: .modified), source: .unstaged)
        let (diff, comparison) = try await client.wholeDiff(selection, ignoresWhitespace: false)
        return (selection, diff, comparison)
    }

    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func findsBlocksOfEachKind() async throws {
        let (_, _, comparison) = try await compare("a\nquita\nb\nlet x = 1\nc\n", "a\nb\nlet x = 2\nc\nnuevo\n")
        #expect(comparison.blocks.map(\.kind) == [.removed, .changed, .added])
        #expect(comparison.left.map(\.text) == ["a", "quita", "b", "let x = 1", "c"])
        #expect(comparison.right.map(\.text) == ["a", "b", "let x = 2", "c", "nuevo"])
        #expect(comparison.left[3].changes == [8..<9])
        #expect(comparison.moves.isEmpty)
    }

    @Test func recognisesMovedCode() async throws {
        let function = "func calcularTotal() {\n    return precio * cantidad\n}\n"
        let rest = (1...12).map { "let valor\($0) = \($0)\n" }.joined()
        let (_, _, comparison) = try await compare(function + rest, rest + function.replacingOccurrences(of: "    return", with: "  return"))
        #expect(comparison.moves == [.init(left: 0..<3, right: 12..<15)])
        #expect(comparison.blocks.allSatisfy { $0.kind == .moved })
        // A lone brace is not moved code.
        let (_, _, braces) = try await compare("}\na\nb\nc\n", "a\nb\nc\n}\n")
        #expect(braces.moves.isEmpty)
    }

    @Test func bothVersionsStayFaceToFace() async throws {
        let (_, _, comparison) = try await compare("a\nb\nc\n", "a\n1\n2\n3\nb\nc\n")
        let layout = ComparisonLayout(comparison), line = ComparisonLayout.lineHeight
        #expect(layout.height == 6 * line)
        #expect(layout.offsets(at: 0).left == 0)
        // After the three new lines, "b" is in front of "b".
        let after = layout.offsets(at: 4.5 * line)
        #expect(abs((1 * line + after.left) - (4 * line + after.right)) < 0.001)
        // While reading them, the right moves and the left waits.
        #expect(layout.offsets(at: 2 * line).right == layout.offsets(at: 3 * line).right)
        #expect(layout.offsets(at: 3 * line).left - layout.offsets(at: 2 * line).left == line)
        // Level at both ends, and every point can be reached.
        for total in [150.0, 5000] {
            #expect(layout.reading(scroll: 0, visible: 100, total: total) == 0)
            #expect(layout.reading(scroll: total - 100, visible: 100, total: total) == total)
            let y = layout.scroll(toRead: total / 3, visible: 100, total: total)
            #expect(abs(layout.reading(scroll: y, visible: 100, total: total) - total / 3) < 0.01)
        }
        #expect(layout.block(at: 2 * line) == 0)
        #expect(layout.block(at: 0) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func bigFilesAreQuick() async throws {
        let old = (1...40_000).map { "let valor\($0) = calcular(\($0 % 50))" }
        var new = old
        for index in stride(from: 5, to: 40_000, by: 20) { new[index] = "let cambiado = calcular(\(index % 7))" }
        let start = Date.now
        let (_, _, comparison) = try await compare(old.joined(separator: "\n"), new.joined(separator: "\n"))
        #expect(comparison.blocks.count == 2000)
        #expect(Date.now.timeIntervalSince(start) < 15)
        print("BIG", Date.now.timeIntervalSince(start))
    }

    @Test func joinsWhatIsChosen() async throws {
        let (_, diff, comparison) = try await compare("a\nviejo\nb\nfin", "a\nnuevo\nb\r\nfin\notra\n")
        #expect(text(comparison.merged(diff, [:])) == "a\nnuevo\nb\r\nfin\notra\n")
        let left = Dictionary(uniqueKeysWithValues: comparison.blocks.map { ($0.id, MergeChoice.onlyLeft) })
        #expect(text(comparison.merged(diff, left)) == "a\nviejo\nb\nfin")
        let both = Dictionary(uniqueKeysWithValues: comparison.blocks.map { ($0.id, MergeChoice(left: true, right: true)) })
        // The left had no final newline, but something follows it now.
        #expect(text(comparison.merged(diff, both)) == "a\nviejo\nb\nfin\nnuevo\nb\r\nfin\notra\n")
        let none = Dictionary(uniqueKeysWithValues: comparison.blocks.map { ($0.id, MergeChoice(left: false, right: false)) })
        #expect(text(comparison.merged(diff, none)) == "a\n")
        #expect(comparison.result(both).count == comparison.left.count + comparison.right.count - comparison.right.count { $0.block == nil })
    }

    @Test func copiesOneChangeAndPutsItBack() async throws {
        let (selection, diff, comparison) = try await compare("a\nb\nc\nd\ne\n", "A\nb\nc\nd\nE\n")
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.compare(selection)
        #expect(store.isComparing)
        await store.revert(comparison.lines(of: comparison.blocks[0]), of: diff)
        #expect(text(try client.readFile("f.swift")) == "a\nb\nc\nd\nE\n")
        #expect(store.isComparing)
        await store.undoRevert()
        #expect(text(try client.readFile("f.swift")) == "A\nb\nc\nd\nE\n")
        await store.toggleStaging(comparison.lines(of: comparison.blocks[1]), of: diff)
        #expect(text(try await client.run("show", ":f.swift")) == "a\nb\nc\nd\nE\n")
        #expect(store.errorMessage == nil)
    }

    @Test func savesTheResultOnlyOverWhatWasRead() async throws {
        let (selection, diff, comparison) = try await compare("a\nb\nc\nd\ne\n", "A\nb\nc\nd\nE\n")
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.compare(selection)
        store.isMerging = true
        try Data("otra cosa\n".utf8).write(to: folder.appendingPathComponent("f.swift"))
        await store.save(comparison, [0: .onlyLeft], of: diff)
        #expect(store.errorMessage != nil)
        #expect(text(try client.readFile("f.swift")) == "otra cosa\n")
        store.errorMessage = nil
        try Data("A\nb\nc\nd\nE\n".utf8).write(to: folder.appendingPathComponent("f.swift"))
        await store.save(comparison, [0: .init(left: true, right: true)], of: diff)
        #expect(text(try client.readFile("f.swift")) == "a\nA\nb\nc\nd\nE\n")
        #expect(!store.isMerging)
        await store.undoRevert()
        #expect(text(try client.readFile("f.swift")) == "A\nb\nc\nd\nE\n")
    }
}
