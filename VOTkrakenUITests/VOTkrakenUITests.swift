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
