import SwiftUI

/// Colours one line at a time. What a line needs to know from the ones above it is its `State`.
struct SyntaxHighlighter: Sendable {
    /// Where a line starts: in plain code, or inside a comment or string opened before.
    enum State: Hashable, Sendable {
        case code
        case inside(span: Int, depth: Int)
    }

    /// A comment or string that can take several lines.
    struct Span: Sendable {
        let open: String
        let close: String
        var isComment = true
        /// Swift and Rust allow comments inside comments.
        var nests = false

        static let block = Span(open: "/*", close: "*/"), nestedBlock = Span(open: "/*", close: "*/", nests: true)
        static let markup = Span(open: "<!--", close: "-->")
        static func string(_ mark: String) -> Span { Span(open: mark, close: mark, isComment: false) }
    }

    private let lineComment: String?
    private let spans: [Span]
    private let keywords: Set<String>

    init?(fileName: String) {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "swift":
            self.init("//", [.nestedBlock, .string("\"\"\"")], "actor as async await break case catch class continue default defer do else enum extension false fileprivate final for func guard if import in init inout internal is let mutating nil nonisolated override private protocol public repeat return self Self some static struct subscript super switch throw throws true try var weak where while")
        case "js", "jsx", "ts", "tsx", "mjs", "cjs":
            self.init("//", [.block, .string("`")], "as async await break case catch class const continue default delete do else enum export extends false finally for from function if implements import in instanceof interface let new null of return static super switch this throw true try type typeof undefined var void while yield")
        case "py":
            self.init("#", [.string("\"\"\""), .string("'''")], "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield")
        case "rs":
            self.init("//", [.nestedBlock], "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while")
        case "c", "h", "cpp", "hpp", "cc", "m", "mm", "java", "kt", "cs", "go", "metal", "dart", "php":
            let type = (fileName as NSString).pathExtension.lowercased()
            let strings: [Span] = ["java", "kt", "dart"].contains(type) ? [.string("\"\"\"")] : type == "go" ? [.string("`")] : []
            self.init("//", [type == "kt" ? .nestedBlock : .block] + strings, "abstract auto bool boolean break byte case catch char class const continue default defer delete do double else enum extends extern false final finally float for fun func go goto if implements import in inline int interface long map namespace new nil null nullptr operator override package private protected public range return short signed sizeof static struct super switch template this throw throws true try type typedef typename union unsigned using val var virtual void volatile when while")
        case "rb":
            self.init("#", [], "begin break case class def do else elsif end ensure false for if in module next nil not or and require rescue return self super then true unless until when while yield")
        case "sh", "bash", "zsh":
            self.init("#", [], "case do done elif else esac export fi for function if in local return then until while")
        case "yml", "yaml", "toml": self.init("#", [], "true false null yes no")
        case "json": self.init(nil, [], "true false null")
        case "sql":
            self.init("--", [.block], "select from where insert into values update set delete create table alter drop join left right inner outer on and or not null as order by group having limit SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE ALTER DROP JOIN LEFT RIGHT INNER OUTER ON AND OR NOT NULL AS ORDER BY GROUP HAVING LIMIT")
        case "css": self.init(nil, [.block], "")
        case "scss", "less": self.init("//", [.block], "")
        case "html", "xml", "plist", "svg": self.init(nil, [.markup], "")
        default: return nil
        }
    }

    private init(_ lineComment: String?, _ spans: [Span], _ keywords: String) {
        self.lineComment = lineComment
        self.spans = spans
        self.keywords = Set(keywords.split(separator: " ").map(String.init))
    }

    func highlight(_ line: String, from state: State = .code) -> AttributedString {
        guard line.utf8.count < 2000 else { return AttributedString(line) } // Minified files.
        var result = AttributedString()
        _ = scan(line, from: state) { text, color in
            var piece = AttributedString(text)
            if let color { piece.foregroundColor = color }
            result += piece
        }
        return result
    }

    /// Only for the lines that do not start in plain code.
    func states<ID: Hashable>(_ lines: [(id: ID, text: String)]) -> [ID: State] {
        guard !spans.isEmpty else { return [:] }
        var state = start(lines.lazy.map(\.text)), result: [ID: State] = [:]
        for line in lines {
            if state != .code { result[line.id] = state }
            // Most lines neither open nor close anything.
            switch state {
            case .code: guard spans.contains(where: { line.text.contains($0.open) }) else { continue }
            case .inside(let span, _): guard line.text.contains(spans[span].close) || spans[span].nests else { continue }
            }
            guard line.text.utf8.count < 2000 else { continue }
            state = scan(line.text, from: state) { _, _ in }
        }
        return result
    }

    /// A diff can start in the middle of a comment: it does if it is closed before any is opened.
    private func start(_ lines: some Sequence<String>) -> State {
        for (index, span) in spans.enumerated() where span.open != span.close {
            for line in lines {
                let close = line.range(of: span.close)?.lowerBound, open = line.range(of: span.open)?.lowerBound
                if let close, open.map({ close < $0 }) ?? true { return .inside(span: index, depth: 1) }
                if open != nil { break }
            }
        }
        return .code
    }

    /// Goes through a line in pieces, and says where the next one starts.
    private func scan(_ line: String, from state: State, _ emit: (Substring, Color?) -> Void) -> State {
        var rest = line[...]

        func take(_ end: String.Index, _ color: Color?) {
            emit(rest[..<end], color)
            rest = rest[end...]
        }

        /// Up to the end of the comment or string, or of the line.
        func take(_ span: Int, depth: Int, after start: String.Index) -> State {
            let marks = spans[span]
            var depth = depth, index = start
            while index < rest.endIndex {
                let ahead = rest[index...]
                if ahead.hasPrefix(marks.close) {
                    index = rest.index(index, offsetBy: marks.close.count)
                    depth -= 1
                    if depth == 0 { break }
                } else if marks.nests, ahead.hasPrefix(marks.open) {
                    index = rest.index(index, offsetBy: marks.open.count)
                    depth += 1
                } else if !marks.isComment, ahead.first == "\\" {
                    index = rest.index(index, offsetBy: 2, limitedBy: rest.endIndex) ?? rest.endIndex
                } else {
                    index = rest.index(after: index)
                }
            }
            if index > rest.startIndex { take(index, marks.isComment ? Theme.Code.comment : Theme.Code.string) }
            return depth == 0 ? .code : .inside(span: span, depth: depth)
        }

        if case .inside(let span, let depth) = state {
            let next = take(span, depth: depth, after: rest.startIndex)
            guard next == .code else { return next }
        }
        while let first = rest.first {
            if let span = spans.firstIndex(where: { rest.hasPrefix($0.open) }) {
                let next = take(span, depth: 1, after: rest.index(rest.startIndex, offsetBy: spans[span].open.count))
                guard next == .code else { return next }
            } else if let lineComment, rest.hasPrefix(lineComment) {
                take(rest.endIndex, Theme.Code.comment)
            } else if first == "\"" || first == "'" || first == "`" {
                take(endOfString(rest, quote: first), Theme.Code.string)
            } else if first.isLetter || first == "_" {
                let end = rest.firstIndex { !$0.isLetter && !$0.isNumber && $0 != "_" } ?? rest.endIndex
                let word = String(rest[..<end])
                let color = keywords.contains(word) ? Theme.Code.keyword
                    : first.isUppercase ? Theme.Code.type : nil
                take(end, color)
            } else if first.isNumber {
                take(rest.firstIndex { !$0.isHexDigit && !"._xob".contains($0) } ?? rest.endIndex, Theme.Code.number)
            } else {
                // Group plain characters to keep the number of runs low.
                let next = rest.dropFirst().firstIndex { character in
                    character.isLetter || character.isNumber || "_\"'`".contains(character) || character == lineComment?.first
                        || spans.contains { $0.open.first == character }
                }
                take(next ?? rest.endIndex, nil)
            }
        }
        return .code
    }

    private func endOfString(_ text: Substring, quote: Character) -> String.Index {
        var index = text.index(after: text.startIndex), escaped = false
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == quote { return index }
        }
        // An unmatched quote is more likely an apostrophe than a string.
        return quote == "'" ? text.index(after: text.startIndex) : text.endIndex
    }
}

extension SyntaxHighlighter {
    /// Both versions are read apart: a comment can be open in only one of them.
    func states(_ hunks: [DiffHunk]) -> [DiffLine.ID: State] {
        var result: [DiffLine.ID: State] = [:]
        for hunk in hunks {
            result.merge(states(hunk.lines.filter { $0.kind == .removed || $0.kind == .context }.map { ($0.id, $0.text) })) { $1 }
            // Lines in both are shown as they are now.
            for line in hunk.lines where line.kind == .context { result[line.id] = nil }
            result.merge(states(hunk.lines.filter { $0.kind == .added || $0.kind == .context }.map { ($0.id, $0.text) })) { $1 }
        }
        return result
    }
}
