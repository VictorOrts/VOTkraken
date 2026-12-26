import SwiftUI
import Testing
@testable import VOTkraken

@Suite struct SyntaxHighlighterTests {
    /// The pieces of each line with one colour.
    private func pieces(_ code: String, _ file: String, _ color: Color) -> [String] {
        let highlighter = SyntaxHighlighter(fileName: file)!
        let lines = code.components(separatedBy: "\n").enumerated().map { (id: $0.offset, text: $0.element) }
        let states = highlighter.states(lines)
        return lines.map { line in
            let text = highlighter.highlight(line.text, from: states[line.id] ?? .code)
            #expect(String(text.characters) == line.text)
            return text.runs.filter { $0.foregroundColor == color }.map { String(text[$0.range].characters) }.joined()
        }
    }

    @Test func followsCommentsOverSeveralLines() {
        #expect(pieces("a /* uno\ndos let\n*/ let b", "f.js", Theme.Code.comment) == ["/* uno", "dos let", "*/"])
        #expect(pieces("/* a /* b */\nc */ d", "f.swift", Theme.Code.comment) == ["/* a /* b */", "c */"])
        #expect(pieces("/* a /* b */\nc */ d", "f.c", Theme.Code.comment) == ["/* a /* b */", ""])
        #expect(pieces("<a><!-- x\ny --></a>", "f.html", Theme.Code.comment) == ["<!-- x", "y -->"])
        #expect(pieces("let a = \"/* no\"\nlet b", "f.swift", Theme.Code.comment) == ["", ""])
        #expect(pieces("// /* no\nlet b", "f.swift", Theme.Code.comment) == ["// /* no", ""])
    }

    @Test func followsStringsOverSeveralLines() {
        #expect(pieces("let a = \"\"\"\n  let \\\"\"\" b\n  \"\"\" + c", "f.swift", Theme.Code.string) == ["\"\"\"", "  let \\\"\"\" b", "  \"\"\""])
        #expect(pieces("x = '''\ndef\n'''", "f.py", Theme.Code.string) == ["'''", "def", "'''"])
        #expect(pieces("const a = `uno\nif`; if", "f.ts", Theme.Code.string) == ["`uno", "if`"])
    }

    @Test func readsEachSideOfADiffApart() {
        let diff = FileDiff(Data("@@ -1,4 +1,4 @@\n-let a = 1\n+let a = 1 /*\n let b\n+*/\n let c\n-*/\n".utf8))
        let highlighter = SyntaxHighlighter(fileName: "f.swift")!
        let states = highlighter.states(diff.hunks)
        #expect(states.keys.sorted().map { diff.hunks[0].lines[$0].text } == ["let a = 1", "let b", "*/", "*/"])
        // Without an open comment, one that closes means the fragment starts inside it.
        let middle = FileDiff(Data("@@ -8,3 +8,3 @@\n texto\n-viejo */\n+nuevo */\n let b\n".utf8))
        #expect(highlighter.states(middle.hunks).keys.sorted() == [0, 1, 2])
    }
}
