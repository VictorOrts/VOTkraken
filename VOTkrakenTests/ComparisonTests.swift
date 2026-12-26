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
        await store.save(comparison.merged(diff, [0: .onlyLeft]), over: comparison.merged(diff, [:]))
        #expect(store.errorMessage != nil)
        #expect(text(try client.readFile("f.swift")) == "otra cosa\n")
        store.errorMessage = nil
        try Data("A\nb\nc\nd\nE\n".utf8).write(to: folder.appendingPathComponent("f.swift"))
        await store.save(comparison.merged(diff, [0: .init(left: true, right: true)]), over: comparison.merged(diff, [:]))
        #expect(text(try client.readFile("f.swift")) == "a\nA\nb\nc\nd\nE\n")
        #expect(!store.isMerging)
        await store.undoRevert()
        #expect(text(try client.readFile("f.swift")) == "A\nb\nc\nd\nE\n")
    }

    /// Opens a file of the repository as the user would.
    private func open(_ file: FileChange, _ source: DiffSource) async throws -> (store: RepositoryStore, diff: FileDiff, comparison: Comparison) {
        let store = RepositoryStore(client: client), selection = FileSelection(file: file, source: source)
        await store.refresh()
        await store.compare(selection)
        #expect(store.isComparing)
        let (diff, comparison) = try await client.wholeDiff(selection, ignoresWhitespace: false)
        return (store, diff, comparison)
    }

    @Test func takesOneChangeOutOfWhatIsStaged() async throws {
        _ = try await compare("a\nb\nc\nd\ne\n", "A\nb\nc\nd\nE\n")
        _ = try await client.run("add", "-A")
        let (store, diff, comparison) = try await open(FileChange(path: "f.swift", kind: .modified), .staged)
        await store.toggleStaging(comparison.lines(of: comparison.blocks[0]), of: diff)
        #expect(store.errorMessage == nil)
        #expect(text(try await client.run("show", ":f.swift")) == "a\nb\nc\nd\nE\n")
        #expect(text(try client.readFile("f.swift")) == "A\nb\nc\nd\nE\n")
    }

    @Test func savesFromACommitOnlyAfterAsking() async throws {
        _ = try await compare("a\nb\nc\nd\ne\n", "A\nb\nc\nd\nE\n")
        _ = try await client.run("commit", "-am", "Cambia")
        let hash = text(try await client.run("rev-parse", "HEAD")).trimmingCharacters(in: .whitespacesAndNewlines)
        let mine = "algo posterior\n"
        try Data(mine.utf8).write(to: folder.appendingPathComponent("f.swift"))
        let (store, diff, comparison) = try await open(FileChange(path: "f.swift", kind: .modified), .commit(hash))
        store.isMerging = true
        await store.save(comparison.merged(diff, [1: .onlyLeft]), over: comparison.merged(diff, [:]))
        #expect(text(try client.readFile("f.swift")) == mine)
        let confirmation = try #require(store.confirmation)
        await confirmation.action()
        #expect(store.errorMessage == nil)
        #expect(text(try client.readFile("f.swift")) == "A\nb\nc\nd\ne\n")
        await store.undoRevert()
        #expect(text(try client.readFile("f.swift")) == mine)
    }

    @Test func savesBetweenBranches() async throws {
        _ = try await compare("a\nb\nc\nd\ne\n", "a\nb\nc\nd\ne\n")
        _ = try await client.run("switch", "-c", "otra")
        try Data("A\nb\nc\nd\nE\n".utf8).write(to: folder.appendingPathComponent("f.swift"))
        _ = try await client.run("commit", "-am", "Cambia")
        let (store, diff, comparison) = try await open(FileChange(path: "f.swift", kind: .modified), .range(base: "main", head: "otra"))
        await store.save(comparison.merged(diff, [0: .init(left: true, right: true)]), over: comparison.merged(diff, [:]))
        await store.confirmation?.action()
        #expect(text(try client.readFile("f.swift")) == "a\nA\nb\nc\nd\nE\n")
    }

    @Test func comparesRenamedFiles() async throws {
        let body = (1...20).map { "linea \($0)\n" }.joined()
        _ = try await compare(body, body)
        _ = try await client.run("mv", "f.swift", "nuevo.swift")
        try Data(body.replacingOccurrences(of: "linea 7\n", with: "otra 7\n").utf8).write(to: folder.appendingPathComponent("nuevo.swift"))
        _ = try await client.run("add", "-A")
        let (store, diff, comparison) = try await open(FileChange(path: "nuevo.swift", originalPath: "f.swift", kind: .renamed), .staged)
        #expect(comparison.blocks.map(\.kind) == [.changed])
        #expect(comparison.left.count == 20)
        await store.save(comparison.merged(diff, [0: .onlyLeft]), over: comparison.merged(diff, [:]))
        await store.confirmation?.action()
        #expect(text(try client.readFile("nuevo.swift")) == body)
    }

    @Test func leavesOutSpacesWhenAsked() async throws {
        let (selection, _, comparison) = try await compare("a\n  b\nc\n", "a\n      b\nC\n")
        #expect(comparison.left.count { $0.block != nil } == 2)
        let (_, without) = try await client.wholeDiff(selection, ignoresWhitespace: true)
        #expect(without.left.compactMap { $0.block == nil ? nil : $0.text } == ["c"])
        #expect(without.left.map(\.text) == ["a", "  b", "c"])
        #expect(without.right.map(\.text) == ["a", "      b", "C"])
    }

    @Test func neverChangesLineEndingsBehindTheUser() async throws {
        // Git hides these CR when comparing, so a result made from the comparison would lose them.
        _ = try await compare("a\nb\nc\n", "a\nb\nc\n")
        _ = try await client.run("config", "core.autocrlf", "true")
        let mine = "a\r\nB\r\nc\r\n"
        try Data(mine.utf8).write(to: folder.appendingPathComponent("f.swift"))
        let (store, diff, comparison) = try await open(FileChange(path: "f.swift", kind: .modified), .unstaged)
        await store.save(comparison.merged(diff, [0: .init(left: true, right: true)]), over: comparison.merged(diff, [:]))
        #expect(!text(try client.readFile("f.swift")).replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        store.errorMessage = nil
        await store.revert(comparison.lines(of: comparison.blocks[0]), of: diff)
        #expect(!text(try client.readFile("f.swift")).replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    private static let conflicted = "a\n<<<<<<< HEAD\nmío\n=======\nsuyo\n>>>>>>> otra\nb\n<<<<<<< HEAD\n=======\nsolo suyo\n>>>>>>> otra\nfin"

    @Test func showsBothSidesOfAConflict() throws {
        let file = try #require(ConflictFile(Data(Self.conflicted.utf8))), comparison = Comparison(file)
        #expect(comparison.left.map(\.text) == ["a", "mío", "b", "fin"])
        #expect(comparison.right.map(\.text) == ["a", "suyo", "b", "solo suyo", "fin"])
        #expect(comparison.blocks.map(\.kind) == [.conflict, .conflict])
        #expect(Set((comparison.left + comparison.right).map(\.id)).count == 6)
        // What has no choice yet asks for one, and there is nothing to save.
        #expect(comparison.result([:]).map(\.id).filter { $0 < 0 } == [-1, -2])
        #expect(file.resolved([0: .onlyLeft]) == nil)
        #expect(file.resolved([0: .onlyLeft, 1: MergeChoice(left: false, right: false)]) == nil)
        #expect(text(try #require(file.resolved([0: .onlyLeft, 1: MergeChoice()]))) == "a\nmío\nb\nsolo suyo\nfin")
        #expect(text(try #require(file.resolved([0: .init(left: true, right: true), 1: .onlyLeft]))) == "a\nmío\nsuyo\nb\nfin")
        #expect(comparison.result([0: .init(left: true, right: true), 1: .onlyLeft]).map(\.text) == ["a", "mío", "suyo", "b", "fin"])
    }

    @Test func findsTextInBothVersions() async throws {
        let (_, _, comparison) = try await compare("Aguja\nb\nvieja aguja\nc\n", "Aguja\nb\nnueva aguja\nc\nd\naguja\n")
        let layout = ComparisonLayout(comparison), line = ComparisonLayout.lineHeight
        #expect(comparison.places(of: "aguja", in: layout) == [.init(isLeft: false, line: 0), .init(isLeft: true, line: 2),
                                                              .init(isLeft: false, line: 2), .init(isLeft: false, line: 5)])
        #expect(comparison.places(of: "", in: layout).isEmpty)
        #expect(layout.position(ofLine: 5, isLeft: false) == 5 * line)
    }

    @Test func comparesAnyTwoFiles() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("vot otros \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let one = outside.appendingPathComponent("uno.txt"), two = outside.appendingPathComponent("dos.txt")
        try Data("a\nb\n".utf8).write(to: one)
        try Data("a\nB\n".utf8).write(to: two)
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.compare(one, with: two)
        let selection = try #require(store.selectedFile)
        #expect(store.isComparing && store.diff?.additions == 1)
        let (diff, comparison) = try await client.wholeDiff(selection, ignoresWhitespace: false)
        await store.save(comparison.merged(diff, [0: .onlyLeft]), over: comparison.merged(diff, [:]))
        #expect(store.errorMessage == nil)
        #expect(try String(contentsOf: two, encoding: .utf8) == "a\nb\n")
        #expect(store.diff?.hunks.isEmpty == true)
        await store.undoRevert()
        #expect(try String(contentsOf: two, encoding: .utf8) == "a\nB\n")
        #expect(store.diff?.additions == 1)
        store.closeComparison()
        #expect(store.selectedFile == nil)
    }

    @Test func findsWhatAConflictWasBefore() async throws {
        let file = folder.appendingPathComponent("f.txt")
        func save(_ lines: [String]) async throws {
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
            _ = try await client.run("add", "-A")
            _ = try await client.run("commit", "-m", "f")
        }
        let main = try await client.run("branch", "--show-current").trimmedString
        let middle = (1...20).map { "línea \($0)" }
        try await save(["título", "segunda"] + middle + ["fin"])
        _ = try await client.run("switch", "-c", "otra")
        // A change that git joins on its own, right before a line that both added at the end.
        try await save(["título suyo", "segunda"] + middle.map { $0 == "línea 10" ? "diez" : $0 } + ["fin", "suya"])
        _ = try await client.run("switch", main)
        try await save(["título mío", "extra", "segunda"] + middle + ["fin", "mía"])
        _ = try await client.run("merge", "otra", codes: [1])
        let conflict = try #require(ConflictFile(client.readFile("f.txt"))), comparison = Comparison(conflict)
        let base = try #require(try await client.conflictBase(of: "f.txt", comparison))
        #expect(base.lines.count == 23)
        #expect(base.ranges.count == 2)
        #expect(base.ranges.first.map { Array(base.lines[$0]) } == ["título"])
        #expect(base.ranges.last == 23..<23)
        #expect(try await client.conflictBase(of: "no existe", comparison) == nil)
    }

    @Test func placesCommentsAsTheForgesExpect() async throws {
        let old = (1...20).map { "línea \($0)" }
        var new = old
        new[9] = "cambiada"
        new.insert("nueva", at: 0)
        let (_, _, comparison) = try await compare(old.joined(separator: "\n") + "\n", new.joined(separator: "\n") + "\n")
        // An equal line goes to the right, with its number there.
        #expect(comparison.commentPlace(.init(isLeft: true, line: 4)) == .init(isLeft: false, line: 5))
        #expect(comparison.otherLine(of: .init(isLeft: false, line: 5)) == 4)
        // A changed one stays on its side.
        #expect(comparison.commentPlace(.init(isLeft: true, line: 9)) == .init(isLeft: true, line: 9))
        #expect(comparison.otherLine(of: .init(isLeft: false, line: 10)) == nil)
        #expect([6, 7, 13, 14].map { comparison.isNearChange(.init(isLeft: false, line: $0)) } == [false, true, true, false])
    }
}
