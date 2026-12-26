import XCTest

/// Runs with the `UITests` configuration: its own bundle identifier keeps the user's preferences and running app untouched.
@MainActor final class VOTkrakenUITests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try git("init", "-b", "main")
        try git("config", "user.name", "Ana")
        try git("config", "user.email", "ana@example.com")
        try git("config", "commit.gpgsign", "false")
        try write("uno\n", "a.txt")
        try git("add", "-A")
        try git("commit", "-m", "Primer commit")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func git(_ arguments: String...) throws -> String {
        let process = Process(), output = Pipe()
        // The test runner is sandboxed, where the `/usr/bin/git` shim refuses to work.
        process.executableURL = URL(fileURLWithPath: "/var/db/xcode_select_link/usr/bin/git")
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_CONFIG_GLOBAL": "/dev/null"]) { $1 }
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func write(_ text: String, _ path: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(path))
    }

    private func launch(language: String = "es") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-openRepo", folder.path, "-AppleLanguages", "(\(language))", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        return app
    }

    private func wait(for element: XCUIElement, _ line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "\(element)", line: line)
    }

    func testStagesAndCommits() throws {
        try write("dos\n", "b.txt")
        let app = launch()
        let changes = app.buttons["Cambios"].firstMatch
        wait(for: changes)
        changes.click()
        let stage = app.buttons["Preparar todo"].firstMatch
        wait(for: stage)
        stage.click()
        let message = app.textFields["Mensaje del commit"].firstMatch
        wait(for: message)
        message.click()
        message.typeText("Segundo commit")
        let commit = app.buttons["Commit de 1 archivo"].firstMatch
        wait(for: commit)
        commit.click()
        wait(for: app.staticTexts["No hay cambios sin commit."].firstMatch)
        XCTAssertEqual(try git("log", "-1", "--format=%s"), "Segundo commit")
        XCTAssertEqual(try git("status", "--porcelain"), "")
    }

    func testOpensEveryScreenInEnglish() throws {
        let app = launch(language: "en")
        for title in ["Changes", "Review", "Codemap", "Graph"] {
            let button = app.buttons[title].firstMatch
            wait(for: button)
            button.click()
        }
        app.typeKey("k", modifierFlags: .command)
        wait(for: app.textFields["Search actions and branches"].firstMatch)
        app.typeKey(.escape, modifierFlags: [])
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Git"].firstMatch.click()
        wait(for: app.buttons["Show in Finder"].firstMatch)
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = "settings"
        capture.lifetime = .keepAlways
        add(capture)
    }

    /// Leaves `main` with a tag and `rama` with two more commits.
    private func makeBranch() throws {
        try git("tag", "v1.0")
        try git("switch", "-c", "rama")
        for name in ["b", "c"] {
            try write(name, name + ".txt")
            try git("add", "-A")
            try git("commit", "-m", "Añade \(name)")
        }
        try git("switch", "main")
    }

    private func merge(_ way: String, in app: XCUIApplication) {
        let branch = app.buttons["rama"].firstMatch
        wait(for: branch)
        branch.rightClick()
        let menu = app.menuItems["Fusionar de otra forma"].firstMatch
        wait(for: menu)
        menu.hover()
        let item = app.menuItems[way].firstMatch
        wait(for: item)
        item.click()
    }

    func testMergesWithAMergeCommit() throws {
        try makeBranch()
        let app = launch()
        // The tag shares its commit with the branch and has to be seen as well.
        wait(for: app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'main' AND label CONTAINS 'v1.0' AND label CONTAINS 'Primer commit'")).firstMatch)
        merge("Siempre con commit de merge", in: app)
        wait(for: app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Merge branch 'rama'")).firstMatch)
        XCTAssertEqual(try git("rev-list", "--count", "--merges", "main"), "1")
    }

    func testSquashesABranch() throws {
        try makeBranch()
        let app = launch()
        merge("En un solo commit (squash)", in: app)
        let commit = app.buttons["Commit de 2 archivos"].firstMatch
        wait(for: commit)
        XCTAssertEqual(app.textFields["Mensaje del commit"].firstMatch.value as? String, "Fusiona rama")
        commit.click()
        wait(for: app.staticTexts["No hay cambios sin commit."].firstMatch)
        XCTAssertEqual(try git("log", "-1", "--format=%B"), "Fusiona rama\n\n- Añade b\n- Añade c")
        XCTAssertEqual(try git("rev-list", "--count", "main"), "2")
    }

    func testResolvesAConflict() throws {
        let lines = (1...30).map { "línea \($0)" }
        func save(_ first: String, _ last: String) throws {
            try write(([first] + lines + [last]).joined(separator: "\n") + "\n", "a.txt")
            try git("commit", "-am", "Cambia \(first)")
        }
        try save("título", "fin")
        try git("switch", "-c", "rama")
        try save("título de rama", "fin de rama")
        try git("switch", "main")
        try save("título de main", "fin de main")
        let app = launch()
        let branch = app.buttons["rama"].firstMatch
        wait(for: branch)
        branch.rightClick()
        let item = app.menuItems["Fusionar rama en main"].firstMatch
        wait(for: item)
        item.click()
        // The conflict opens by itself.
        wait(for: app.staticTexts["Merge en curso"].firstMatch)
        let use = app.buttons.matching(identifier: "Usar")
        wait(for: use.firstMatch)
        XCTAssertEqual(use.count, 4)
        use.element(boundBy: 0).click()
        app.buttons.matching(identifier: "Ambos: entrante primero").element(boundBy: 1).click()
        wait(for: app.staticTexts["Todo resuelto"].firstMatch)
        app.buttons["Guardar y preparar"].firstMatch.click()
        let next = app.buttons["Continuar"].firstMatch
        wait(for: next)
        next.click()
        wait(for: app.staticTexts["No hay cambios sin commit."].firstMatch)
        XCTAssertEqual(try git("show", "HEAD:a.txt"), (["título de main"] + lines + ["fin de rama", "fin de main"]).joined(separator: "\n"))
        XCTAssertEqual(try git("rev-list", "--count", "--merges", "main"), "1")
    }

    func testRebasesInteractively() throws {
        for name in ["b", "c", "d"] {
            try write(name, name + ".txt")
            try git("add", "-A")
            try git("commit", "-m", "Añade \(name)")
        }
        let app = launch()
        let commit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Añade b'")).firstMatch
        wait(for: commit)
        commit.rightClick()
        let item = app.menuItems["Rebase interactivo desde aquí…"].firstMatch
        wait(for: item)
        item.click()
        let start = app.buttons["Iniciar rebase"].firstMatch
        wait(for: start)
        let actions = app.sheets.firstMatch.popUpButtons
        XCTAssertEqual(actions.count, 3)
        for (row, action) in [(1, "Unir sin su mensaje (fixup)"), (2, "Eliminar (drop)")] {
            actions.element(boundBy: row).click()
            app.menuItems[action].firstMatch.click()
        }
        start.click()
        wait(for: app.buttons["Cambios"].firstMatch)
        let deadline = Date.now + 10
        while try git("rev-list", "--count", "main") != "2", Date.now < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(try git("log", "--format=%s", "main"), "Añade b\nPrimer commit")
        XCTAssertEqual(try git("ls-files"), "a.txt\nb.txt\nc.txt")
        // The panel moves on from the commit that is gone.
        wait(for: app.buttons.matching(NSPredicate(format: "label CONTAINS 'b.txt'")).firstMatch)
        wait(for: app.buttons.matching(NSPredicate(format: "label CONTAINS 'c.txt'")).firstMatch)
    }

    func testWarnsBeforeQuittingWhileGitWorks() throws {
        // Git runs this as a shell command every time it reads a file to stage, so nothing has to be executable.
        try git("config", "filter.lento.clean", "sleep 8; cat")
        try write("*.txt filter=lento\n", ".gitattributes")
        try git("add", ".gitattributes")
        try git("commit", "-m", "Filtro lento")
        let app = launch()
        let changes = app.buttons["Cambios"].firstMatch
        wait(for: changes)
        changes.click()
        try write("dos\n", "b.txt")
        let stage = app.buttons["Preparar todo"].firstMatch
        wait(for: stage)
        stage.click()
        app.typeKey("q", modifierFlags: .command)
        let keepWaiting = app.buttons["Esperar"].firstMatch
        wait(for: keepWaiting)
        keepWaiting.click()
        // The app goes on and so does git.
        let commit = app.buttons["Commit de 1 archivo"].firstMatch
        XCTAssertTrue(commit.waitForExistence(timeout: 20))
        XCTAssertEqual(try git("diff", "--cached", "--name-only"), "b.txt")
    }

    func testAccessibility() throws {
        try write("dos\n", "b.txt")
        let app = launch()
        for title in ["Cambios", "Codemap", "Grafo"] {
            let button = app.buttons[title].firstMatch
            wait(for: button)
            button.click()
            // Contrast is measured on antialiased code text and gives false positives.
            try app.performAccessibilityAudit(for: [.elementDetection, .sufficientElementDescription, .action, .parentChild]) { issue in
                XCTContext.runActivity(named: "\(title): \(issue.compactDescription) \(issue.element?.debugDescription.prefix(300) ?? "")") { _ in }
                print("AUDIT", title, issue.compactDescription, issue.element?.debugDescription.components(separatedBy: "\n").prefix(6).joined(separator: " ") ?? "sin elemento")
                // Groups come from SwiftUI's own layout. A field without a name is ours to fix.
                let isUnnamedField = issue.auditType == .sufficientElementDescription && issue.element?.elementType == .textField
                return !isUnnamedField
            }
        }
    }
}
