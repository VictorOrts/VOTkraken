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

    /// Leaves a merge with two conflicts in a file, and the app open on it.
    private func launchInConflict(_ lines: [String]) throws -> XCUIApplication {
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
        return app
    }

    func testResolvesAConflict() throws {
        let lines = (1...30).map { "línea \($0)" }
        let app = try launchInConflict(lines)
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

    private func element(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func drag(_ source: XCUIElement, to target: XCUIElement) {
        source.click(forDuration: 0.5, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.5)
    }

    /// Git works while the test goes on.
    private func expect(_ expected: String, from arguments: String..., line: UInt = #line) throws {
        var output = ""
        let deadline = Date.now + 10
        repeat {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/var/db/xcode_select_link/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = folder
            process.standardOutput = pipe
            try process.run()
            output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            process.waitUntilExit()
            if output == expected { return }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date.now < deadline
        XCTAssertEqual(output, expected, line: line)
    }

    func testDragsABranchOntoAnother() throws {
        try makeBranch()
        try write("m", "m.txt")
        try git("add", "-A")
        try git("commit", "-m", "Avanza main")
        let app = launch()
        let main = app.buttons["main"].firstMatch, branch = app.buttons["rama"].firstMatch
        wait(for: branch)
        drag(branch, to: main)
        let rebase = app.buttons["Rebase de rama sobre main"].firstMatch
        wait(for: rebase)
        app.buttons["Cancelar"].firstMatch.click()
        XCTAssertTrue(rebase.waitForNonExistence(timeout: 5))
        drag(branch, to: main)
        wait(for: rebase)
        rebase.click()
        try expect("Añade c\nAñade b\nAvanza main\nPrimer commit", from: "log", "--format=%s", "rama")
        wait(for: branch)
        drag(branch, to: main)
        let merge = app.buttons["Fusionar rama en main"].firstMatch
        wait(for: merge)
        merge.click()
        try expect(try git("rev-parse", "rama"), from: "rev-parse", "main")
        try expect("main", from: "branch", "--show-current")
    }

    func testDragsCommitsInTheGraph() throws {
        for name in ["b", "c", "d"] {
            try write(name, name + ".txt")
            try git("add", "-A")
            try git("commit", "-m", "Añade \(name)")
        }
        let app = launch()
        wait(for: element("Añade d", in: app))
        drag(element("Añade b", in: app), to: element("Añade d", in: app))
        let above = app.buttons["Colocar encima"].firstMatch
        wait(for: above)
        above.click()
        try expect("Añade b\nAñade d\nAñade c\nPrimer commit", from: "log", "--format=%s", "main")
        app.typeKey("z", modifierFlags: [.command, .option])
        try expect("Añade d\nAñade c\nAñade b\nPrimer commit", from: "log", "--format=%s", "main")
        Thread.sleep(forTimeInterval: 1)
        drag(element("Añade d", in: app), to: element("Añade c", in: app))
        let squash = app.buttons["Unir los dos commits (squash)"].firstMatch
        wait(for: squash)
        squash.click()
        try expect("3", from: "rev-list", "--count", "main")
        XCTAssertEqual(try git("show", "--format=", "--name-only", "HEAD"), "c.txt\nd.txt")
    }

    func testPullAndPushMenusHaveNames() throws {
        let app = launch()
        let toolbar = app.toolbars.firstMatch
        for (name, option) in [("Opciones de Pull", nil), ("Opciones de Push", "Force push (with lease)…")] {
            let menu = toolbar.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR title == %@", name, name)).firstMatch
            wait(for: menu)
            menu.click()
            if let option { wait(for: app.menuItems[option].firstMatch) } else { wait(for: toolbar.menuItems.firstMatch) }
            let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
            capture.name = name
            capture.lifetime = .keepAlways
            add(capture)
            app.typeKey(.escape, modifierFlags: [])
        }
    }

    func testShortcutsPaletteAndTabs() throws {
        try makeBranch()
        let app = launch()
        wait(for: app.buttons["rama"].firstMatch)
        for (key, title) in [("1", "Cambios"), ("3", "Codemap"), ("4", "Revisión"), ("5", "Pull requests"), ("6", "Issues"), ("2", "Grafo")] {
            app.typeKey(key, modifierFlags: .command)
            let selected = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", title)).firstMatch
            wait(for: selected)
        }
        // Words in any order, and Return runs the first one.
        app.typeKey("k", modifierFlags: .command)
        let search = app.textFields["Buscar acciones y ramas"].firstMatch
        wait(for: search)
        search.typeText("rama checkout\r")
        try expect("rama", from: "branch", "--show-current")
        app.typeKey("k", modifierFlags: .command)
        wait(for: search)
        search.typeText("ir a")
        search.typeKey(.downArrow, modifierFlags: [])
        search.typeKey(.downArrow, modifierFlags: [])
        search.typeText("\r")
        wait(for: app.buttons.matching(NSPredicate(format: "label == 'Codemap' AND selected == true")).firstMatch)

        app.typeKey("b", modifierFlags: .command)
        wait(for: app.sheets.firstMatch)
        app.typeText("nueva\r")
        try expect("nueva", from: "branch", "--show-current")

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.buttons["nueva"].firstMatch.waitForNonExistence(timeout: 5))
        app.typeKey("t", modifierFlags: [.command, .shift])
        wait(for: app.buttons["nueva"].firstMatch)
    }

    func testSearchesTheDiffAndStagesLines() throws {
        let lines = (1...40).map { "línea \($0)" }
        try write(lines.joined(separator: "\n") + "\n", "b.txt")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        var changed = lines
        changed[1] = "aguja uno"
        changed[20] = "  línea   21"
        changed[38] = "aguja dos"
        try write(changed.joined(separator: "\n") + "\n", "b.txt")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("1", modifierFlags: .command)
        let fragments = app.buttons.matching(identifier: "Preparar fragmento")
        wait(for: fragments.firstMatch)
        XCTAssertEqual(fragments.count, 3)
        app.typeKey("f", modifierFlags: .command)
        let find = app.textFields["Buscar en el diff"].firstMatch
        wait(for: find)
        find.typeText("aguja")
        wait(for: app.staticTexts["1 de 2"].firstMatch)
        find.typeText("\r\r")
        wait(for: app.staticTexts["2 de 2"].firstMatch)
        app.buttons["Cerrar búsqueda"].firstMatch.click()

        app.descendants(matching: .any)["Opciones"].firstMatch.click()
        app.menuItems["Ignorar espacios"].firstMatch.click()
        XCTAssertTrue(fragments.firstMatch.waitForNonExistence(timeout: 5))
        app.descendants(matching: .any)["Opciones"].firstMatch.click()
        app.menuItems["Ignorar espacios"].firstMatch.click()
        wait(for: fragments.firstMatch)
        fragments.element(boundBy: 0).click()
        try expect("1\t1\tb.txt", from: "diff", "--cached", "--numstat")
        XCTAssertTrue(try git("diff", "--cached").contains("+aguja uno"))
    }

    func testComparesAndJoinsAFile() throws {
        let filler = (1...30).map { "let valor\($0) = calcular(\($0), modo: .normal)" }
        let moved = ["func sumarImportes(_ importes: [Double]) -> Double {", "    importes.reduce(0, +)", "}"]
        let old = ["import Foundation", "", "// Precio por defecto", "let precio = 30", ""] + moved + filler[..<10] + ["let sobra = true"] + filler[10...]
        let new = ["import Foundation", "", "// Precio por defecto", "let precio = 45", ""] + filler[..<10] + filler[10..<20]
            + ["// Todo esto es nuevo", "struct Factura {", "    let total: Double", "    let fecha: Date", "}"] + filler[20...] + moved
        try write(old.joined(separator: "\n") + "\n", "Precio.swift")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        try write(new.joined(separator: "\n") + "\n", "Precio.swift")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("1", modifierFlags: .command)
        let compare = app.buttons["Comparar"].firstMatch
        wait(for: compare)
        compare.click()
        wait(for: app.staticTexts["Cambio 1 de 5"].firstMatch)
        XCTAssertEqual(app.windows.count, 1)
        capture(app, "cuenta-comparador-1")
        for number in 2...5 {
            app.typeKey(.downArrow, modifierFlags: .command)
            wait(for: app.staticTexts["Cambio \(number) de 5"].firstMatch)
            if number != 3 { sleep(1); capture(app, "cuenta-comparador-\(number)") }
        }
        // Takes the old price back, and then puts the new one again.
        for _ in 1...4 { app.typeKey(.upArrow, modifierFlags: .command) }
        let take = app.buttons["Recuperar lo de la izquierda en el cambio 1"].firstMatch
        wait(for: take)
        take.click()
        let undo = app.buttons["Deshacer el cambio"].firstMatch
        wait(for: undo)
        XCTAssertTrue(try String(contentsOf: folder.appendingPathComponent("Precio.swift"), encoding: .utf8).contains("let precio = 30"))
        capture(app, "cuenta-comparador-quitado")
        undo.click()
        wait(for: app.staticTexts["Cambios: 5"].firstMatch.exists ? app.staticTexts["Cambios: 5"].firstMatch : app.staticTexts["Cambio 1 de 5"].firstMatch)

        app.descendants(matching: .any)["Combinar"].firstMatch.click()
        let left = app.buttons["Coger la izquierda en el cambio 1"].firstMatch
        wait(for: left)
        left.click()
        app.buttons["Coger la derecha en el cambio 1"].firstMatch.click()
        sleep(1)
        capture(app, "cuenta-comparador-combinar")
        app.buttons["Guardar resultado"].firstMatch.click()
        XCTAssertTrue(left.waitForNonExistence(timeout: 5))
        let saved = try String(contentsOf: folder.appendingPathComponent("Precio.swift"), encoding: .utf8)
        XCTAssertEqual(saved, new.joined(separator: "\n").replacingOccurrences(of: "precio = 45", with: "precio = 30") + "\n")
        app.typeKey(.escape, modifierFlags: [])
        wait(for: compare)
    }

    func testComparesOtherKindsOfFiles() throws {
        func image(_ color: NSColor) throws -> Data {
            let image = NSImage(size: NSSize(width: 80, height: 60), flipped: false) { color.setFill(); $0.fill(); return true }
            return try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        }
        let long = "let lista = [" + (1...120).map(String.init).joined(separator: ", ") + "]"
        let huge = (1...40_000).map { "let valor\($0) = calcular(\($0 % 50))" }
        try image(.systemRed).write(to: folder.appendingPathComponent("a.png"))
        try write("uno\n\(long)\ntres\n", "b.swift")
        try write(huge.joined(separator: "\n") + "\n", "c.swift")
        try write("uno\n  dos\ntres\n", "d.swift")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        try image(.systemBlue).write(to: folder.appendingPathComponent("a.png"))
        try write("uno\n\(long.replacingOccurrences(of: "119", with: "999"))\ntres\n", "b.swift")
        try write(huge.enumerated().map { $0.offset % 40 == 7 ? "let cambiado = \($0.offset)" : $0.element }.joined(separator: "\n") + "\n", "c.swift")
        try write("uno\n      dos\nTRES\n", "d.swift")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("1", modifierFlags: .command)
        let compare = app.buttons["Comparar"].firstMatch
        wait(for: compare)
        app.typeKey("d", modifierFlags: .command)
        wait(for: app.staticTexts["1 de 4"].firstMatch)
        sleep(1)
        capture(app, "cuenta-tentaculo-imagen")

        app.typeKey(.rightArrow, modifierFlags: [.command, .option])
        wait(for: app.staticTexts["Cambio 1 de 1"].firstMatch)
        let center = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
        for _ in 1...20 { center.scroll(byDeltaX: -300, deltaY: 0) }
        sleep(1)
        XCTAssertTrue(app.staticTexts["Cambio 1 de 1"].firstMatch.exists)
        capture(app, "cuenta-tentaculo-larga")

        app.typeKey(.rightArrow, modifierFlags: [.command, .option])
        wait(for: app.staticTexts["Cambio 1 de 1000"].firstMatch)
        for _ in 1...20 { center.scroll(byDeltaX: 0, deltaY: -900) }
        XCTAssertTrue(app.staticTexts["Cambio 1 de 1000"].firstMatch.waitForNonExistence(timeout: 5))
        sleep(1)
        capture(app, "cuenta-tentaculo-enorme")

        app.typeKey(.rightArrow, modifierFlags: [.command, .option])
        wait(for: app.staticTexts["4 de 4"].firstMatch)
        sleep(1)
        app.descendants(matching: .any)["Opciones"].firstMatch.click()
        app.menuItems["Ignorar espacios"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["Combinar"].firstMatch.waitForNonExistence(timeout: 5))
        capture(app, "cuenta-tentaculo-espacios")
        app.descendants(matching: .any)["Opciones"].firstMatch.click()
        app.menuItems["Ignorar espacios"].firstMatch.click()
        wait(for: app.descendants(matching: .any)["Combinar"].firstMatch)
        app.typeKey(.escape, modifierFlags: [])
        wait(for: compare)
    }

    func testJoinsFromACommit() throws {
        try write("a\nb\nc\nd\ne\n", "b.txt")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        try write("A\nb\nc\nd\nE\n", "b.txt")
        try git("commit", "-am", "Cambia")
        let app = launch()
        let row = app.staticTexts["Cambia"].firstMatch
        wait(for: row)
        row.click()
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS 'b.txt'")).firstMatch
        wait(for: file)
        file.click()
        let compare = app.buttons["Comparar"].firstMatch
        wait(for: compare)
        compare.click()
        wait(for: app.staticTexts["Cambio 1 de 2"].firstMatch)
        app.descendants(matching: .any)["Combinar"].firstMatch.click()
        let all = app.buttons["Todo de la izquierda"].firstMatch
        wait(for: all)
        all.click()
        app.typeKey("s", modifierFlags: .command)
        let save = app.sheets.buttons["Guardar"].firstMatch
        wait(for: save)
        capture(app, "cuenta-tentaculo-commit")
        XCTAssertEqual(try git("status", "--porcelain"), "")
        save.click()
        wait(for: app.buttons["Deshacer el cambio"].firstMatch)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("b.txt"), encoding: .utf8), "a\nb\nc\nd\ne\n")
    }

    func testResolvesAConflictFaceToFace() throws {
        let lines = (1...30).map { "línea \($0)" }
        let app = try launchInConflict(lines)
        let open = app.buttons["Resolver en Tentáculo"].firstMatch
        wait(for: open)
        open.click()
        wait(for: app.staticTexts["Pendientes: 2 de 2"].firstMatch)
        let save = app.buttons["Guardar y preparar"].firstMatch
        XCTAssertFalse(save.isEnabled)
        wait(for: app.staticTexts["Línea 1"].firstMatch)
        capture(app, "cuenta-tentaculo-conflicto")

        app.typeKey("f", modifierFlags: .command)
        let find = app.textFields["Buscar en las dos versiones"].firstMatch
        wait(for: find)
        find.typeText("fin\r")
        wait(for: app.staticTexts["1 de 2"].firstMatch)
        find.typeText("\r")
        wait(for: app.staticTexts["2 de 2"].firstMatch)
        sleep(1)
        capture(app, "cuenta-tentaculo-buscar")
        app.buttons["Cerrar búsqueda"].firstMatch.click()

        app.typeKey(.upArrow, modifierFlags: .command)
        app.buttons["Coger la izquierda en el cambio 1"].firstMatch.click()
        app.typeKey(.downArrow, modifierFlags: .command)
        sleep(1)
        app.buttons["Coger la izquierda en el cambio 2"].firstMatch.click()
        app.buttons["Coger la derecha en el cambio 2"].firstMatch.click()
        wait(for: app.staticTexts["Todo resuelto"].firstMatch)
        app.buttons["Escribir en el resultado"].firstMatch.click()
        let editor = app.textViews["Resultado"].firstMatch
        wait(for: editor)
        editor.click()
        app.typeKey(.downArrow, modifierFlags: .command)
        app.typeText("a \"mano\" --x")
        capture(app, "cuenta-tentaculo-escribir")
        save.click()
        let next = app.buttons["Continuar"].firstMatch
        wait(for: next)
        next.click()
        wait(for: app.staticTexts["No hay cambios sin commit."].firstMatch)
        XCTAssertEqual(try git("show", "HEAD:a.txt"), (["título de main"] + lines + ["fin de main", "fin de rama", "a \"mano\" --x"]).joined(separator: "\n"))
    }

    func testComparesTwoFilesFromAnywhere() throws {
        let other = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("votkraken-otro-\(UUID().uuidString).txt")
        try Data("uno\nDOS\n".utf8).write(to: other)
        defer { try? FileManager.default.removeItem(at: other) }
        try write("uno\ndos\n", "b.txt")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("1", modifierFlags: .command)
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS 'b.txt'")).firstMatch
        wait(for: file)
        file.rightClick()
        app.menuItems["Comparar con otro archivo…"].firstMatch.click()
        let left = app.buttons["Izquierda: sin elegir"].firstMatch
        wait(for: left)
        capture(app, "cuenta-tentaculo-dos")
        left.click()
        sleep(1)
        app.typeKey("g", modifierFlags: [.command, .shift])
        sleep(1)
        app.typeText(other.path + "\r")
        sleep(1)
        app.typeKey(.return, modifierFlags: [])
        wait(for: app.buttons["Izquierda: \(other.lastPathComponent)"].firstMatch)
        app.typeKey(.return, modifierFlags: [])
        wait(for: app.staticTexts["Cambio 1 de 1"].firstMatch)
        sleep(1)
        capture(app, "cuenta-tentaculo-dos-abiertos")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Cambio 1 de 1"].firstMatch.waitForNonExistence(timeout: 5))
    }

    func testShowsTheStartOfLongLines() throws {
        func text(_ word: String) -> String { (1...120).map { "\(word) \($0) " + String(repeating: "larga ", count: 60) }.joined(separator: "\n") + "\n" }
        try write(text("vieja"), "c.txt")
        try git("add", "c.txt")
        try git("commit", "-m", "Larga")
        try write(text("nueva"), "c.txt")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("1", modifierFlags: .command)
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS 'c.txt'")).firstMatch
        wait(for: file)
        file.click()
        app.typeKey("d", modifierFlags: .command)
        wait(for: app.staticTexts["Cambio 1 de 1"].firstMatch)
        sleep(1)
        capture(app, "cuenta-largas")
        // Clear of the numbers, which are to the left of the text.
        func start(_ number: Int) -> Double {
            let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'vieja \(number) ' OR value CONTAINS 'vieja \(number) '")).firstMatch
            wait(for: line)
            return line.frame.minX - app.staticTexts["Preparado"].firstMatch.frame.minX
        }
        XCTAssertGreaterThan(start(1), 30)
        app.typeKey("f", modifierFlags: .command)
        let find = app.textFields["Buscar en las dos versiones"].firstMatch
        wait(for: find)
        sleep(1)
        find.typeText("vieja 110\r")
        wait(for: app.staticTexts["1 de 1"].firstMatch)
        sleep(1)
        capture(app, "cuenta-largas-abajo")
        XCTAssertGreaterThan(start(110), 30)
    }

    func testCommentsFaceToFace() throws {
        let lines = (1...30).map { "línea \($0)" }
        try write(lines.joined(separator: "\n") + "\n", "c.txt")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        try git("switch", "-c", "rama")
        try write(lines.map { $0 == "línea 12" ? "doce" : $0 }.joined(separator: "\n") + "\n", "c.txt")
        try git("commit", "-am", "Doce")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("4", modifierFlags: .command)
        let start = app.buttons["Empezar revisión"].firstMatch
        wait(for: start)
        start.click()
        let file = app.buttons.matching(NSPredicate(format: "label CONTAINS 'c.txt'")).firstMatch
        wait(for: file)
        file.click()
        wait(for: app.buttons["Comparar"].firstMatch)
        app.typeKey("d", modifierFlags: .command)
        let comment = app.buttons["Comentar el cambio 1"].firstMatch
        wait(for: comment)
        comment.click()
        let field = app.textFields["Comentario"].firstMatch
        wait(for: field)
        field.click()
        field.typeText("Mejor con número")
        app.typeKey(.return, modifierFlags: .command)
        wait(for: app.staticTexts["Mejor con número"].firstMatch)
        wait(for: app.buttons["Línea 12, derecha"].firstMatch)

        // A line is also commented from its number, on either side.
        let line = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Línea 3: ' OR value BEGINSWITH 'Línea 3: '")).firstMatch
        wait(for: line)
        line.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: -30, dy: 0)).click()
        wait(for: field)
        field.click()
        field.typeText("Otra")
        app.typeKey(.return, modifierFlags: .command)
        wait(for: app.buttons["Línea 3, derecha"].firstMatch)
        sleep(1)
        capture(app, "cuenta-tentaculo-comentarios")
        app.typeKey(.escape, modifierFlags: [])
        // The plain diff has them too.
        wait(for: app.buttons["Comparar"].firstMatch)
        wait(for: app.staticTexts["Mejor con número"].firstMatch)
    }

    func testComparesTwoBranchesAsATree() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("fuentes/red"), withIntermediateDirectories: true)
        try write("uno\ndos\n", "fuentes/red/cliente.swift")
        try write("fuera\n", "fuentes/viejo.swift")
        try write("igual\n", "igual.txt")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        try git("switch", "-c", "rama")
        try write("uno\ncambiada\n", "fuentes/red/cliente.swift")
        try write("nuevo\n", "fuentes/nuevo.swift")
        try git("rm", "-q", "fuentes/viejo.swift")
        try git("add", "-A")
        try git("commit", "-m", "Rama")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.menuBars.menuBarItems["Repositorio"].click()
        app.menuItems["Comparar carpetas o ramas…"].firstMatch.click()
        let start = app.sheets.buttons["Comparar"].firstMatch
        wait(for: start)
        XCTAssertTrue(start.isEnabled)
        start.click()
        let changed = app.buttons["cliente.swift, distinto"].firstMatch
        wait(for: changed)
        wait(for: app.buttons["nuevo.swift, solo a la derecha"].firstMatch)
        wait(for: app.buttons["viejo.swift, solo a la izquierda"].firstMatch)
        XCTAssertFalse(app.buttons["igual.txt, igual"].exists)
        app.buttons.matching(NSPredicate(format: "label ENDSWITH ' iguales'")).firstMatch.click()
        wait(for: app.buttons["igual.txt, igual"].firstMatch)
        sleep(1)
        capture(app, "cuenta-carpetas")
        changed.click()
        wait(for: app.staticTexts["Cambio 1 de 1"].firstMatch)
        // Escape goes back to the tree, and then to where the user was.
        app.typeKey(.escape, modifierFlags: [])
        wait(for: changed)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(changed.waitForNonExistence(timeout: 5))
    }

    func testTravelsThroughAFile() throws {
        try write("func uno() {\n    print(1)\n}\n", "viejo.swift")
        try git("add", "-A")
        try git("commit", "-m", "Nace", "--author", "Ana <ana@example.com>")
        try write("func uno() {\n    print(1)\n    print(2)\n}\n", "viejo.swift")
        try git("commit", "-am", "Crece", "--author", "Luis <luis@example.com>")
        try git("mv", "viejo.swift", "nuevo.swift")
        try git("commit", "-m", "Cambia de nombre")
        try write("// Cabecera\nfunc uno() {\n    print(1)\n    print(2)\n}\n", "nuevo.swift")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("1", modifierFlags: .command)
        wait(for: app.buttons["Comparar"].firstMatch)
        app.typeKey("d", modifierFlags: [.command, .shift])
        wait(for: app.staticTexts["Versión 4 de 4"].firstMatch)
        wait(for: app.staticTexts["1 línea nueva"].firstMatch)
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.leftArrow, modifierFlags: [])
        wait(for: app.staticTexts["Versión 2 de 4"].firstMatch)
        wait(for: app.staticTexts["Entonces se llamaba viejo.swift"].firstMatch)
        let line = app.buttons["Línea 2:     print(1)"].firstMatch
        wait(for: line)
        line.click()
        let born = app.buttons["Ir a cuando se escribió"].firstMatch
        wait(for: born)
        sleep(1)
        capture(app, "cuenta-tinta")
        born.click()
        wait(for: app.staticTexts["Versión 1 de 4"].firstMatch)
        // The timeline is dragged, from one end to the other.
        let track = app.descendants(matching: .any)["Línea del tiempo"].firstMatch
        track.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).click(forDuration: 0.1, thenDragTo: track.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)))
        wait(for: app.staticTexts["Versión 4 de 4"].firstMatch)
        app.radioButtons["Antigüedad"].firstMatch.click()
        sleep(1)
        capture(app, "cuenta-tinta-edad")
        app.typeKey(.escape, modifierFlags: [])
        wait(for: app.buttons["Comparar"].firstMatch)
    }

    func testSplitsACommit() throws {
        let lines = (1...20).map { "línea \($0)" }
        try write(lines.joined(separator: "\n") + "\n", "c.txt")
        try git("add", "-A")
        try git("commit", "-m", "Base")
        try write(lines.map { $0 == "línea 2" ? "dos" : $0 == "línea 15" ? "quince" : $0 }.joined(separator: "\n") + "\n", "c.txt")
        try write("nuevo\n", "d.txt")
        try git("add", "-A")
        try git("commit", "-m", "Dos cosas")
        try write("fin\n", "e.txt")
        try git("add", "-A")
        try git("commit", "-m", "Después")
        let tree = try git("rev-parse", "HEAD^{tree}")
        let app = launch()
        let commit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Dos cosas'")).firstMatch
        wait(for: commit)
        commit.rightClick()
        let item = app.menuItems["Partir en dos…"].firstMatch
        wait(for: item)
        item.click()
        let change = app.buttons["Cambio 1 de c.txt"].firstMatch
        wait(for: change)
        change.click()
        let message = app.textFields["Mensaje: Primero"].firstMatch
        message.click()
        message.typeText("Solo el dos")
        sleep(1)
        capture(app, "rebase-partir")
        let split = app.buttons["Partir"].firstMatch
        XCTAssertTrue(split.isEnabled)
        split.click()
        wait(for: app.staticTexts["Sin conflictos. Los archivos quedan exactamente como están ahora."].firstMatch)
        XCTAssertEqual(app.sheets.firstMatch.popUpButtons.count, 3)
        sleep(1)
        capture(app, "rebase-taller")
        app.buttons["Iniciar rebase"].firstMatch.click()
        let deadline = Date.now + 10
        while try git("rev-list", "--count", "main") != "5", Date.now < deadline { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(try git("log", "-n", "3", "--format=%s", "main"), "Después\nDos cosas\nSolo el dos")
        XCTAssertEqual(try git("rev-parse", "main^{tree}"), tree)
        XCTAssertEqual(try git("show", "--format=", "--name-only", "main~2"), "c.txt")
        XCTAssertEqual(try git("status", "--porcelain"), "")
    }

    func testPushesAndPullsWithCounts() throws {
        let server = folder.path + "-servidor.git"
        defer { try? FileManager.default.removeItem(atPath: server) }
        try git("init", "--bare", "-b", "main", server)
        try git("remote", "add", "origin", server)
        try git("push", "-u", "origin", "main")
        try git("commit", "--allow-empty", "-m", "Por enviar")
        let app = launch()
        let toolbar = app.toolbars.firstMatch
        let push = toolbar.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Push' AND label CONTAINS '1'")).firstMatch
        wait(for: push)
        app.typeKey("p", modifierFlags: [.command, .shift])
        try expect(try git("rev-parse", "main"), from: "--git-dir", server, "rev-parse", "main")
        XCTAssertTrue(push.waitForNonExistence(timeout: 10))

        // Someone else's commit reaches the server.
        try git("commit", "--allow-empty", "-m", "De otra persona")
        let other = try git("rev-parse", "main")
        try git("push", "origin", "main")
        try git("reset", "--hard", "HEAD~1")
        app.typeKey("f", modifierFlags: [.command, .shift])
        let pull = toolbar.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Pull' AND label CONTAINS '1'")).firstMatch
        wait(for: pull)
        app.typeKey("l", modifierFlags: [.command, .shift])
        try expect(other, from: "rev-parse", "main")
    }

    func testEditsAConflictByHand() throws {
        try git("switch", "-c", "rama")
        try write("rama\n", "a.txt")
        try git("commit", "-am", "Rama")
        try git("switch", "main")
        try write("main\n", "a.txt")
        try git("commit", "-am", "Main")
        let app = launch()
        merge("Siempre con commit de merge", in: app)
        let edit = app.buttons["Editar"].firstMatch
        wait(for: edit)
        edit.click()
        let editor = app.textViews["Resultado del conflicto"].firstMatch
        wait(for: editor)
        editor.click()
        editor.typeKey("a", modifierFlags: .command)
        editor.typeText("a mano\n")
        app.buttons["Guardar y preparar"].firstMatch.click()
        try expect("a mano", from: "show", ":a.txt")
        app.buttons["Continuar"].firstMatch.click()
        try expect("1", from: "rev-list", "--count", "--merges", "main")
    }

    func testLoadsMoreCommitsWhileScrolling() throws {
        // 3000 commits at once, without 3000 processes.
        var stream = ""
        for number in 1...3000 {
            stream += "commit refs/heads/larga\ncommitter Ana <ana@example.com> \(1_700_000_000 + number) +0000\ndata <<FIN\nCommit \(number)\nFIN\n"
        }
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/var/db/xcode_select_link/usr/bin/git")
        process.arguments = ["fast-import", "--quiet"]
        process.currentDirectoryURL = folder
        process.standardInput = input
        try process.run()
        input.fileHandleForWriting.write(Data(stream.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        try git("switch", "larga")
        let app = launch()
        let graph = element("Commit 3000", in: app)
        wait(for: graph)
        let first = element("Commit 1,", in: app)
        for _ in 0..<12 where !first.exists {
            graph.exists ? graph.scroll(byDeltaX: 0, deltaY: -60_000) : app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).scroll(byDeltaX: 0, deltaY: -60_000)
        }
        XCTAssertTrue(first.exists)
    }

    func testSwitchesBranchesAndRestoresTheSession() throws {
        try makeBranch()
        let app = launch()
        let branch = app.buttons["rama"].firstMatch
        wait(for: branch)
        branch.doubleClick()
        try expect("rama", from: "branch", "--show-current")
        // The branch menu of the toolbar.
        let menu = app.toolbars.firstMatch.menuButtons.matching(NSPredicate(format: "title == 'Rama actual: rama'")).firstMatch
        wait(for: menu)
        menu.click()
        let main = app.menuItems["main"].firstMatch
        wait(for: main)
        main.click()
        try expect("main", from: "branch", "--show-current")

        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(es)", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        wait(for: app.buttons["rama"].firstMatch)
    }

    func testShowsWhetherThereIsAnAccount() throws {
        let app = launch()
        wait(for: app.buttons["main"].firstMatch)
        app.typeKey(",", modifierFlags: .command)
        let accounts = app.buttons["Cuentas"].firstMatch
        wait(for: accounts)
        accounts.click()
        let signIn = app.buttons["Iniciar sesión con GitHub"].firstMatch, signOut = app.buttons["Cerrar sesión"].firstMatch
        if signOut.waitForExistence(timeout: 2) { signOut.click() } // Left by a run that was cut short.
        wait(for: signIn)
        app.descendants(matching: .any)["Usar un token"].firstMatch.click()
        let field = app.secureTextFields["github.com"].firstMatch
        wait(for: field)
        field.click()
        field.typeText("falso")
        app.buttons.matching(NSPredicate(format: "label == 'Guardar' AND enabled == true")).firstMatch.click()
        wait(for: signOut)
        signOut.click()
        XCTAssertTrue(signOut.waitForNonExistence(timeout: 5))
        wait(for: signIn)
    }

    func testOpensAFolderFromOutside() async throws {
        let other = folder.appendingPathComponent("otro-repo")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try git("init", "-b", "main", other.path)
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.vot.VOTkraken.uitests").first
        let bundle = try XCTUnwrap(running?.bundleURL)
        _ = try await NSWorkspace.shared.open([other], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration())
        // The new tab.
        wait(for: app.buttons["otro-repo"].firstMatch)
        XCTAssertEqual(app.windows.count, 1)
    }

    func testAddsStagedChangesToAnOlderCommit() throws {
        try write("b\n", "b.txt")
        try git("add", "-A")
        try git("commit", "-m", "Segundo commit")
        try write("uno\ndos\n", "a.txt")
        try git("add", "a.txt")
        let app = launch()
        let commit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Primer commit'")).firstMatch
        wait(for: commit)
        commit.rightClick()
        let item = app.menuItems["Añadir lo preparado a este commit"].firstMatch
        wait(for: item)
        item.click()
        try expect("uno\ndos", from: "show", "HEAD~1:a.txt")
        XCTAssertEqual(try git("log", "--format=%s"), "Segundo commit\nPrimer commit")
        XCTAssertEqual(try git("status", "--porcelain"), "")
    }

    func testOffersToPublish() throws {
        let app = launch()
        let publish = app.buttons["Publicar en GitHub o GitLab…"].firstMatch
        wait(for: publish)
        publish.click()
        let sheet = app.sheets.firstMatch
        wait(for: sheet.buttons["Iniciar sesión con GitHub"].firstMatch)
        XCTAssertFalse(sheet.buttons["Publicar"].firstMatch.isEnabled)
        sheet.radioButtons["GitLab"].firstMatch.click()
        wait(for: sheet.buttons["Iniciar sesión con GitLab"].firstMatch)
        XCTAssertFalse(sheet.buttons["Publicar"].firstMatch.isEnabled)
    }

    func testInitializesAFolder() throws {
        let place = folder.deletingLastPathComponent().appendingPathComponent("nuevo-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.menuBars.menuBarItems["Archivo"].click()
        app.menuItems["Inicializar una carpeta…"].firstMatch.click()
        wait(for: app.buttons["Elegir"].firstMatch)
        app.typeKey("g", modifierFlags: [.command, .shift])
        Thread.sleep(forTimeInterval: 1)
        app.typeText(place.path + "\r")
        Thread.sleep(forTimeInterval: 1)
        app.buttons["Elegir"].firstMatch.click()
        let commits = app.sheets.checkBoxes["Hacer el primer commit con estos archivos"].firstMatch
        wait(for: commits)
        capture(app, "cuenta-inicializar")
        commits.click()
        app.sheets.buttons["Inicializar"].firstMatch.click()
        let readme = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'README.md' OR value CONTAINS 'README.md'")).firstMatch
        wait(for: readme)
        XCTAssertTrue(FileManager.default.fileExists(atPath: place.appendingPathComponent(".gitignore").path))
        capture(app, "cuenta-inicializada")
    }

    func testWritesTheReleaseNotes() throws {
        try git("tag", "v1.0")
        try write("b\n", "b.txt")
        try git("add", "-A")
        try git("commit", "-m", "Añade las notas")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey("k", modifierFlags: .command)
        let search = app.textFields["Buscar acciones y ramas"].firstMatch
        wait(for: search)
        search.typeText("Notas de la versión\r")
        let notes = app.sheets.firstMatch.textViews.firstMatch
        wait(for: notes)
        let written = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS '- Añade las notas'"), object: notes)
        XCTAssertEqual(XCTWaiter.wait(for: [written], timeout: 10), .completed)
        XCTAssertFalse((notes.value as? String ?? "").contains("Primer commit"))
        capture(app, "cuenta-notas")
    }

    func testRemovesACommandWhileEditingIt() throws {
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey(",", modifierFlags: .command)
        let commands = app.buttons["Comandos"].firstMatch
        wait(for: commands)
        commands.click()
        let add = app.buttons["Añadir comando"].firstMatch, remove = app.buttons.matching(identifier: "Quitar")
        wait(for: add)
        while remove.count > 0 { remove.firstMatch.click() } // Left by a run that was cut short.
        add.click()
        add.click()
        let name = app.textFields.matching(NSPredicate(format: "value == 'Nuevo comando'")).element(boundBy: 1)
        wait(for: name)
        name.click()
        name.typeText("x")
        remove.element(boundBy: 1).click()
        remove.firstMatch.click()
        XCTAssertTrue(remove.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testPutsBackARemovedCommand() throws {
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        app.typeKey(",", modifierFlags: .command)
        let commands = app.buttons["Comandos"].firstMatch
        wait(for: commands)
        commands.click()
        let remove = app.buttons.matching(identifier: "Quitar")
        wait(for: app.buttons["Añadir comando"].firstMatch)
        while remove.count > 0 { remove.firstMatch.click() } // Left by a run that was cut short.
        app.buttons["Añadir un ejemplo"].firstMatch.click()
        wait(for: remove.firstMatch)
        remove.firstMatch.click()
        XCTAssertTrue(remove.firstMatch.waitForNonExistence(timeout: 5))
        app.buttons["restoreCommand"].firstMatch.click()
        wait(for: app.textFields.matching(NSPredicate(format: "value == 'Últimos commits'")).firstMatch)
        remove.firstMatch.click()
    }

    func testKeepsOnlySomeFolders() throws {
        for name in ["app", "docs"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
            try write("x\n", name + "/x.txt")
        }
        try git("add", "-A")
        try git("commit", "-m", "Añade la carpeta de documentos y la de la aplicación")
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        let explain = app.buttons["Explicar los cambios"].firstMatch
        if explain.waitForExistence(timeout: 3), explain.isEnabled {
            explain.click()
            wait(for: app.staticTexts["Explicación"].firstMatch)
            capture(app, "cuenta-explicar")
        }
        app.typeKey("k", modifierFlags: .command)
        let search = app.textFields["Buscar acciones y ramas"].firstMatch
        wait(for: search)
        search.typeText("Qué se descarga\r")
        let sheet = app.sheets.firstMatch, only = sheet.checkBoxes["Tener solo algunas carpetas"].firstMatch
        wait(for: only)
        only.click()
        sheet.checkBoxes["app"].firstMatch.click()
        capture(app, "cuenta-carpetas")
        sheet.buttons["Aplicar"].firstMatch.click()
        try expect("app", from: "sparse-checkout", "list")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("docs/x.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("app/x.txt").path))
        app.typeKey("n", modifierFlags: [.command, .shift])
        wait(for: app.sheets.firstMatch.popUpButtons.firstMatch)
        capture(app, "cuenta-clonar")
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let capture = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testChoosesTheLanguage() throws {
        func choose(_ language: String, in app: XCUIApplication) {
            app.typeKey(",", modifierFlags: .command)
            let general = app.buttons["General"].firstMatch
            wait(for: general)
            general.click()
            let picker = app.popUpButtons["language"].firstMatch
            wait(for: picker)
            picker.click()
            app.menuItems[language].firstMatch.click()
        }
        let app = launch()
        wait(for: app.buttons["Cambios"].firstMatch)
        choose("English", in: app)
        let restart = app.buttons["Reiniciar ahora"].firstMatch
        wait(for: restart)
        restart.click()
        // It opens by itself; the new process has no launch arguments, so it shows the chosen language.
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        wait(for: app.buttons["Changes"].firstMatch)
        choose("System", in: app)
        wait(for: app.buttons["Restart now"].firstMatch)
    }

    func testWarnsBeforeQuittingWhileGitWorks() throws {
        try write("*.txt filter=lento\n", ".gitattributes")
        try git("add", ".gitattributes")
        try git("commit", "-m", "Filtro lento")
        let app = launch()
        let changes = app.buttons["Cambios"].firstMatch
        wait(for: changes)
        // Git runs this as a shell command every time it reads a file to stage, so nothing has to be executable.
        // Once open, because the app asks before opening a repository that brings programs.
        try git("config", "filter.lento.clean", "sleep 8; cat")
        changes.click()
        try write("dos\n", "b.txt")
        let stage = app.buttons["Preparar todo"].firstMatch
        // It is there from the start, but does nothing until the app has seen the new file.
        let isReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: stage)
        XCTAssertEqual(XCTWaiter.wait(for: [isReady], timeout: 10), .completed)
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
