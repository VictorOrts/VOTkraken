import Foundation

/// The app's own notes inside the git directory.
enum SavedFile {
    /// `nil` when there is none. One that cannot be read is set aside, because saving again would replace it.
    static func load<Value: Decodable>(_ file: URL) -> Value? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let value = try? JSONDecoder().decode(Value.self, from: data) { return value }
        let copy = file.deletingPathExtension().appendingPathExtension("unreadable.json")
        if !FileManager.default.fileExists(atPath: copy.path) { try? FileManager.default.copyItem(at: file, to: copy) }
        return nil
    }

    static func save(_ value: some Encodable, to file: URL) throws {
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
}
