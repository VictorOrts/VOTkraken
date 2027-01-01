import Foundation
import Testing
@testable import VOTkraken

struct CommitWriterTests {
    @Test func explanationsReadTheMessagesOfTheAuthors() {
        #expect(ChangeExplainer.digest(["Uno\n\nCuerpo"]) == "Uno\nCuerpo")
        #expect(ChangeExplainer.digest(["Dos\n\nCuerpo", "Uno"]) == "- Dos\n- Uno\n")
        #expect(ChangeExplainer.digest(Array(repeating: "Título largo", count: 500)).count <= 1500)
        let explanation = ChangeExplainer.assemble(summary: " Hace algo. ", points: ["- Uno", "uno", "", "hace algo."])
        #expect(explanation == .init(summary: "Hace algo.", points: ["Uno"]))
    }

    private let patch = """
    diff --git a/Una carpeta/a.swift b/Una carpeta/a.swift
    index 1..2 100644
    --- a/Una carpeta/a.swift
    +++ b/Una carpeta/a.swift
    @@ -1 +1,2 @@ struct Caja {
    -let old = 1
    +let new = 1
    +}
    diff --git a/viejo.md b/nuevo.md
    similarity index 90%
    rename from viejo.md
    rename to nuevo.md
    @@ -3 +3 @@ Una frase cualquiera
    +Texto nuevo
    diff --git a/package-lock.json b/package-lock.json
    new file mode 100644
    @@ -0,0 +1 @@
    +"ruido": true
    diff --git a/foto.png b/foto.png
    deleted file mode 100644
    Binary files a/foto.png and /dev/null differ

    """

    @Test func readsFilesKindsAndCounts() {
        let files = CommitContext.files(in: patch)
        #expect(files.map(\.path) == ["Una carpeta/a.swift", "nuevo.md", "package-lock.json", "foto.png"])
        #expect(files.map(\.kind) == [.modified, .renamed, .added, .deleted])
        #expect(files[0].added == 2 && files[0].removed == 1)
        #expect(files[0].lines == ["@@ struct Caja {", "-let old = 1", "+let new = 1"])
        // The sentence git shows next to the position is not part of the change.
        #expect(files[1].lines == ["+Texto nuevo"])
        // Named, but its contents say nothing.
        #expect(files[2].added == 1 && files[2].lines.isEmpty)
    }

    @Test func linesThatLookLikeHeadersAreContent() {
        let files = CommitContext.files(in: "diff --git a/x.sql b/x.sql\n--- a/x.sql\n+++ b/x.sql\n@@ -1 +1 @@\n--- comentario\n+++ suma\n")
        #expect(files.count == 1 && files[0].added == 1 && files[0].removed == 1)
        #expect(files[0].lines == ["--- comentario", "+++ suma"])
    }

    @Test func detectsLanguageAndPrefixes() {
        let spanish = CommitContext(patch: patch, recentMessages: ["Añade la búsqueda de archivos por nombre", "Corrige el cierre de la ventana principal"], fallbackLanguage: "en")
        #expect(spanish.language == "Spanish" && !spanish.usesPrefixes)
        let english = CommitContext(patch: patch, recentMessages: ["feat(ui): add a search field for the files", "fix: close the main window when it is empty"], fallbackLanguage: "es")
        #expect(english.language == "English" && english.usesPrefixes)
        #expect(CommitContext(patch: patch, recentMessages: ["WIP"], fallbackLanguage: "es-ES").language == "Spanish")
    }

    @Test func readsFilesWithTheEndingsOfWindows() {
        let patch = "diff --git a/a.cs b/a.cs\n@@ -1 +1,2 @@\n-uno\r\n+dos\r\n+tres\r\ndiff --git a/b.cs b/b.cs\n@@ -1 +1 @@\n-x\r\n+y\r\n"
        let files = CommitContext.files(in: patch)
        #expect(files.map(\.path) == ["a.cs", "b.cs"])
        #expect(files.first?.added == 2 && files.first?.removed == 1 && files.first?.lines == ["-uno", "+dos", "+tres"])
    }

    @Test func aBigFileDoesNotHideTheSmallOnes() {
        let big = "diff --git a/big.swift b/big.swift\n@@ -0,0 +1 @@\n" + (0..<5000).map { "+    call\($0)()\n" }.joined()
        let context = CommitContext(patch: big + "+func importante() {}\n" + patch, recentMessages: [])
        let text = context.text(limit: 3000)
        #expect(text.count <= 3000)
        #expect(text.contains("+let new = 1") && text.contains("+Texto nuevo") && text.contains("func importante"))
        #expect(!text.contains("ruido") && text.contains("- package-lock.json (added, +1 -0)"))
    }

    @Test func bigCommitsAreReadInParts() {
        #expect(CommitContext(patch: patch, recentMessages: []).parts(limit: 3000).count == 1)
        func file(_ path: String, _ lines: Int) -> String {
            "diff --git a/\(path) b/\(path)\n@@ -0,0 +1 @@\n" + String(repeating: "+    una línea cualquiera\n", count: lines)
        }
        let names = (10..<50).map { "Sources/\($0).swift" }
        let context = CommitContext(patch: names.map { file($0, 30) }.joined() + file("README.md", 5), recentMessages: [])
        let parts = context.parts(limit: 4000, maximum: 5)
        #expect(parts.count == 5)
        #expect(parts[0].heading == "Documentation" && parts[1].heading.hasPrefix("Sources ("))
        // Nothing is lost or read twice, and the parts weigh about the same.
        #expect(parts.flatMap(\.files).map(\.path) == ["README.md"] + names)
        #expect(parts.dropFirst().allSatisfy { (9...11).contains($0.files.count) })
        // One huge file does not leave empty parts.
        let huge = CommitContext(patch: file("a.swift", 5000) + file("b.swift", 1), recentMessages: []).parts(limit: 4000)
        #expect(huge.allSatisfy { !$0.files.isEmpty } && huge.flatMap(\.files).count == 2)
    }

    @Test func pendingTasksAreNotPartOfTheCommit() {
        let tasks = "diff --git a/TAREAS.md b/TAREAS.md\n@@ -1 +1,3 @@\n-- [ ] Tema claro\n+- [x] Tema claro\n+  - [ ] Modelo externo\n+- [~] Aviso si falta git\n"
        let file = CommitContext.files(in: tasks)[0]
        #expect(file.lines == ["+- [x] Tema claro", "+- [~] Aviso si falta git"])
        #expect(file.added == 3 && file.removed == 1)
        // In code it is an array.
        #expect(CommitContext.files(in: "diff --git a/a.swift b/a.swift\n@@ -1 +1 @@\n+- [ ] nada\n")[0].lines.count == 1)
    }

    @Test func recognisesTitlesThatSayNothing() {
        let vague = ["Mejoras de rendimiento y estabilidad", "Mejora de navegación y visualización", "Actualización de la interfaz", "Varios cambios", "Cambios",
                     "Añade, corrige y permite cosas", "Añade y mejora el mapa", "Añade mejoras al mapa", "Several improvements", "feat: updates to the interface", "", String(repeating: "Añade ", count: 20)]
        #expect(vague.filter { !CommitWriter.needsAnotherTitle($0) } == [])
        let clear = ["Mejora la búsqueda por autor", "Evita bloqueos en git", "Añade cambios sin commit al grafo", "fix(ui): close the window", "Update the token when it expires"]
        #expect(clear.filter(CommitWriter.needsAnotherTitle) == [])
    }

    @Test func tidiesWhatTheModelWrites() {
        #expect(CommitWriter.assemble(title: "\"Añade el login.\"\n", points: ["- Uno.", "uno", "Dos"]) == "Añade el login\n\n- Uno\n- Dos")
        #expect(CommitWriter.assemble(title: "Título", points: ["Título", "Solo uno"]) == "Título")
        let repeated = ["nombre", "texto", "buscador"].map { "Añade la etiqueta de accesibilidad para el \($0)" }
        #expect(CommitWriter.assemble(title: "Mejora la accesibilidad", points: repeated) == "Mejora la accesibilidad")
    }

    @Test func patchHasOnlyWhatWillBeCommitted() async throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot ai \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for arguments in [["init", "-b", "main"], ["config", "user.name", "Test"], ["config", "user.email", "test@example.com"], ["config", "commit.gpgsign", "false"]] {
            try await GitRunner.run(arguments, in: folder)
        }
        let client = try await GitClient.open(folder)
        func names(amending: Bool) async throws -> [String] {
            CommitContext.files(in: try await client.patchToCommit(amending: amending)).map(\.path)
        }
        try Data("uno\n".utf8).write(to: folder.appendingPathComponent("año.txt"))
        try await client.stage(try await client.status().unstaged)
        #expect(try await names(amending: false) == ["año.txt"])
        try await client.commit(message: "uno", amend: false)
        try Data("dos\n".utf8).write(to: folder.appendingPathComponent("b.txt"))
        #expect(try await names(amending: false).isEmpty)
        try await client.stage(try await client.status().unstaged)
        #expect(try await names(amending: false) == ["b.txt"])
        // Also when the commit to amend is the first one.
        #expect(try await names(amending: true) == ["año.txt", "b.txt"])
        try await client.commit(message: "dos", amend: false)
        #expect(try await names(amending: true) == ["b.txt"])
    }
}
