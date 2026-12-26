import Foundation

/// A walk through some files, each with an explanation.
struct CodemapTour: Codable, Identifiable, Hashable, Sendable {
    struct Step: Codable, Identifiable, Hashable, Sendable {
        var id = UUID()
        var path: String
        var text = ""
    }

    var id = UUID()
    var name: String
    var steps: [Step] = []

    /// A starting point: the entry of the app and the files others depend on most.
    static func suggested(for map: Codemap) -> CodemapTour? {
        let files = map.files.values.filter { !$0.dependencies.isEmpty || !$0.dependents.isEmpty }
        // Nobody uses the entry point, and it uses many.
        let entry = files.filter { $0.dependents.isEmpty && !$0.path.localizedCaseInsensitiveContains("test") }
            .max { ($0.dependencies.count, $1.path) < ($1.dependencies.count, $0.path) }
        let core = files.filter { $0.path != entry?.path && !$0.dependents.isEmpty }
            .sorted { ($1.dependents.count, $0.path) < ($0.dependents.count, $1.path) }.prefix(6)
        let steps = [entry].compactMap { $0 }.map {
            Step(path: $0.path, text: tr("Punto de partida: ningún otro archivo lo usa y él usa \($0.dependencies.count)."))
        } + core.map { Step(path: $0.path, text: tr("Lo usan \($0.dependents.count) archivos y él usa \($0.dependencies.count).")) }
        return steps.count < 2 ? nil : CodemapTour(name: tr("Recorrido sugerido"), steps: steps)
    }
}

enum CodemapMode: String, CaseIterable, Sendable {
    case dependencies = "Dependencias", size = "Tamaño"
}

/// What the user has open in the map.
struct CodemapState: Sendable {
    var mode = CodemapMode.dependencies
    var coloring = CodemapColoring.category
    /// `nil` until the first map is ready.
    var expanded: Set<String>?
    var selected: String?
    /// Folder shown by the size view.
    var directory = ""
    var codeOnly = true
    var showsFiles = false
}

/// How the map was arranged, to come back to it.
struct CodemapBookmark: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var mode: String
    var coloring: String
    var expanded: Set<String>
    var selected: String?
    var directory: String
}

/// Saved inside the git directory, next to the notes.
struct CodemapGuides: Codable, Equatable, Sendable {
    var tours: [CodemapTour] = []
    var bookmarks: [CodemapBookmark] = []

    private static func file(_ gitDirectory: URL) -> URL { gitDirectory.appendingPathComponent("votkraken-codemap.json") }

    static func load(_ gitDirectory: URL) -> CodemapGuides {
        guard let data = try? Data(contentsOf: file(gitDirectory)) else { return CodemapGuides() }
        return (try? JSONDecoder().decode(CodemapGuides.self, from: data)) ?? CodemapGuides()
    }

    func save(in gitDirectory: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(gitDirectory), options: .atomic)
    }
}
