import Foundation

enum ConflictSide: Sendable { case ours, theirs }

/// A file split at git's conflict markers. Works on bytes, so everything outside a conflict is preserved exactly.
struct ConflictFile: Sendable {
    enum Resolution: Hashable, Sendable {
        case ours, theirs, oursThenTheirs, theirsThenOurs
        case custom(String)
    }

    struct Conflict: Identifiable, Sendable {
        let id: Int
        let oursLabel: String
        let theirsLabel: String
        fileprivate(set) var ours = Data()
        fileprivate(set) var theirs = Data()
        var resolution: Resolution?

        var oursText: String { String(decoding: ours, as: UTF8.self) }
        var theirsText: String { String(decoding: theirs, as: UTF8.self) }

        var result: Data? {
            switch resolution {
            case .ours: ours
            case .theirs: theirs
            case .oursThenTheirs: ours + theirs
            case .theirsThenOurs: theirs + ours
            case .custom(let text): Data(text.utf8)
            case nil: nil
            }
        }
    }

    enum Segment: Identifiable, Sendable {
        case common(id: Int, Data)
        case conflict(Conflict)
        var id: Int {
            switch self {
            case .common(let id, _): id
            case .conflict(let conflict): conflict.id
            }
        }
    }

    let original: Data
    /// What is written by hand is saved in UTF-8, and would mix with any other encoding.
    let isUTF8: Bool
    private(set) var segments: [Segment] = []

    var conflicts: [Conflict] {
        segments.compactMap { if case .conflict(let conflict) = $0 { conflict } else { nil } }
    }
    var unresolvedCount: Int { conflicts.count { $0.resolution == nil } }

    /// `nil` while any conflict is unresolved.
    var resolved: Data? {
        var output = Data()
        for segment in segments {
            switch segment {
            case .common(_, let data): output += data
            case .conflict(let conflict):
                guard let result = conflict.result else { return nil }
                output += result
            }
        }
        return output
    }

    mutating func resolve(_ id: Int, with resolution: Resolution?) {
        if case .custom = resolution, !isUTF8 { return }
        guard let index = segments.firstIndex(where: { $0.id == id }),
              case .conflict(var conflict) = segments[index] else { return }
        conflict.resolution = resolution
        segments[index] = .conflict(conflict)
    }

    /// Whether some line begins like the first and the last marker, even when it is not clear where each part ends.
    static func hasMarkers(_ data: Data) -> Bool {
        ["<<<<<<< ", ">>>>>>> "].allSatisfy { marker in
            data.starts(with: Data(marker.utf8)) || data.range(of: Data(("\n" + marker).utf8)) != nil
        }
    }

    /// The text of a file that both sides changed and has no markers left, or `nil` when it is binary or still has some.
    static func solvedLines(_ data: Data, code: String?) -> [String]? {
        guard ["UU", "AA"].contains(code), !data.contains(0), !hasMarkers(data) else { return nil }
        return data.split(separator: 0x0a, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Fails on unbalanced markers rather than guessing.
    init?(_ data: Data) {
        enum Part { case common, ours, base, theirs }
        original = data
        isUTF8 = String(data: data, encoding: .utf8) != nil
        var part = Part.common
        var common = Data(), oursLabel = "", ours = Data(), theirs = Data()

        func label(_ line: Data) -> String { Data(line.dropFirst(7)).trimmedString }
        func isMarker(_ line: Data, _ character: Character) -> Bool {
            let byte = character.asciiValue!
            guard line.prefix(7).elementsEqual(repeatElement(byte, count: 7)) else { return false }
            let next = line.dropFirst(7).first
            return next == nil || next == 0x20 || next == 0x0a || next == 0x0d
        }

        var rest = data[...]
        while !rest.isEmpty {
            let end = rest.firstIndex(of: 0x0a).map { rest.index(after: $0) } ?? rest.endIndex
            let line = Data(rest[..<end])
            rest = rest[end...]
            switch part {
            case .common where isMarker(line, "<"):
                if !common.isEmpty { segments.append(.common(id: segments.count, common)) }
                common = Data(); ours = Data(); theirs = Data()
                oursLabel = label(line)
                part = .ours
            case .common: common += line
            case .ours where isMarker(line, "|"): part = .base
            case .ours where isMarker(line, "="), .base where isMarker(line, "="): part = .theirs
            case .ours: ours += line
            case .base: break
            case .theirs where isMarker(line, ">"):
                segments.append(.conflict(Conflict(id: segments.count, oursLabel: oursLabel, theirsLabel: label(line),
                                                   ours: ours, theirs: theirs)))
                part = .common
            // A line of the text looks like the separator, a title underlined for example, and there is no telling which one it is.
            case .theirs where isMarker(line, "="): return nil
            case .theirs: theirs += line
            }
        }
        guard part == .common, !segments.isEmpty else { return nil }
        if !common.isEmpty { segments.append(.common(id: segments.count, common)) }
    }
}
