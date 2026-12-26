import SwiftUI

/// Colours one line at a time, so multi-line strings and comments are only recognised on their first line.
struct SyntaxHighlighter: Sendable {
    private let lineComment: String?
    private let keywords: Set<String>

    init?(fileName: String) {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "swift":
            self.init("//", "actor as async await break case catch class continue default defer do else enum extension false fileprivate final for func guard if import in init inout internal is let mutating nil nonisolated override private protocol public repeat return self Self some static struct subscript super switch throw throws true try var weak where while")
        case "js", "jsx", "ts", "tsx", "mjs", "cjs":
            self.init("//", "as async await break case catch class const continue default delete do else enum export extends false finally for from function if implements import in instanceof interface let new null of return static super switch this throw true try type typeof undefined var void while yield")
        case "py":
            self.init("#", "and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return self True try while with yield")
        case "rs":
            self.init("//", "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while")
        case "c", "h", "cpp", "hpp", "cc", "m", "mm", "java", "kt", "cs", "go", "metal", "dart", "php":
            self.init("//", "abstract auto bool boolean break byte case catch char class const continue default defer delete do double else enum extends extern false final finally float for fun func go goto if implements import in inline int interface long map namespace new nil null nullptr operator override package private protected public range return short signed sizeof static struct super switch template this throw throws true try type typedef typename union unsigned using val var virtual void volatile when while")
        case "rb":
            self.init("#", "begin break case class def do else elsif end ensure false for if in module next nil not or and require rescue return self super then true unless until when while yield")
        case "sh", "bash", "zsh":
            self.init("#", "case do done elif else esac export fi for function if in local return then until while")
        case "yml", "yaml", "toml": self.init("#", "true false null yes no")
        case "json": self.init(nil, "true false null")
        case "sql":
            self.init("--", "select from where insert into values update set delete create table alter drop join left right inner outer on and or not null as order by group having limit SELECT FROM WHERE INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE ALTER DROP JOIN LEFT RIGHT INNER OUTER ON AND OR NOT NULL AS ORDER BY GROUP HAVING LIMIT")
        case "css", "scss", "less", "html", "xml", "plist", "svg": self.init(nil, "")
        default: return nil
        }
    }

    private init(_ lineComment: String?, _ keywords: String) {
        self.lineComment = lineComment
        self.keywords = Set(keywords.split(separator: " ").map(String.init))
    }

    func highlight(_ line: String) -> AttributedString {
        guard line.utf8.count < 2000 else { return AttributedString(line) } // Minified files.
        var result = AttributedString()
        var rest = line[...]

        func take(_ end: String.Index, _ color: Color?) {
            var piece = AttributedString(rest[..<end])
            if let color { piece.foregroundColor = color }
            result += piece
            rest = rest[end...]
        }

        while let first = rest.first {
            if let lineComment, rest.hasPrefix(lineComment) {
                take(rest.endIndex, Color(hex: 0x7F8A9A))
            } else if first == "\"" || first == "'" || first == "`" {
                take(endOfString(rest, quote: first), Color(hex: 0xE8A66B))
            } else if first.isLetter || first == "_" {
                let end = rest.firstIndex { !$0.isLetter && !$0.isNumber && $0 != "_" } ?? rest.endIndex
                let word = String(rest[..<end])
                let color = keywords.contains(word) ? Color(hex: 0xE57FC0)
                    : first.isUppercase ? Color(hex: 0x7CC7E8) : nil
                take(end, color)
            } else if first.isNumber {
                take(rest.firstIndex { !$0.isHexDigit && !"._xob".contains($0) } ?? rest.endIndex, Color(hex: 0xB9A5F5))
            } else {
                // Group plain characters to keep the number of runs low.
                let next = rest.dropFirst().firstIndex {
                    $0.isLetter || $0.isNumber || "_\"'`".contains($0) || $0 == lineComment?.first
                }
                take(next ?? rest.endIndex, nil)
            }
        }
        return result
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
