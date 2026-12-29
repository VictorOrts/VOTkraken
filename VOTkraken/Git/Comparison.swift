import Foundation

// Los cálculos de Tentáculo. La explicación general está al principio de Views/ComparisonView.swift.
//
//   Comparison        Las líneas de cada lado, los bloques que cambian y las líneas movidas.
//   MergeChoice       Qué se coge de cada bloque. `result` lo enseña y `merged` lo convierte en los bytes a guardar.
//   ComparisonLayout  A qué altura va cada línea para que lo igual quede enfrentado.
/// Two whole versions of a file, line by line, and what differs between them.
struct Comparison: Equatable, Sendable {
    enum Kind: Sendable { case added, removed, changed, moved, conflict }

    /// Una línea de un lado. Las que son iguales en los dos llevan el mismo `id`, y así se encuentra su pareja.
    struct Line: Equatable, Sendable {
        let id: DiffLine.ID
        let text: String
        /// The block it belongs to, or nothing when both versions have it.
        var block: Int?
        /// Characters that differ from the line in front of it.
        var changes: [Range<Int>] = []
        /// Where the same line is in the other version, when it only changed its place.
        var movedTo: Int?
    }

    /// Un trozo seguido que cambia, con las líneas que ocupa en cada lado. Si solo se añade, `left` está vacío, pero su
    /// posición sigue diciendo dónde iría. Si solo se quita, el vacío es `right`.
    struct Block: Identifiable, Equatable, Sendable {
        let id: Int
        var left: Range<Int>
        var right: Range<Int>
        var kind: Kind
    }

    /// Lines that only changed their place.
    struct Move: Equatable, Sendable {
        let left: Range<Int>
        let right: Range<Int>
    }

    private(set) var left: [Line] = []
    private(set) var right: [Line] = []
    private(set) var blocks: [Block] = []
    private(set) var moves: [Move] = []

    /// Needs a diff with the whole file as context.
    ///
    /// Recorre el diff una vez. Lo igual va a los dos lados; lo quitado, a la izquierda; lo añadido, a la derecha.
    init(_ diff: FileDiff) {
        for line in diff.hunks.lazy.flatMap(\.lines) {
            switch line.kind {
            case .note: continue
            case .context:
                left.append(Line(id: line.id, text: line.text))
                right.append(Line(id: line.id, text: line.text))
            case .added, .removed:
                // Si el último bloque acaba justo aquí, la línea es suya. Si no, hubo líneas iguales en medio y empieza otro.
                if blocks.last.map({ $0.left.upperBound == left.count && $0.right.upperBound == right.count }) != true {
                    blocks.append(Block(id: blocks.count, left: left.count..<left.count, right: right.count..<right.count, kind: .changed))
                }
                let new = Line(id: line.id, text: line.text, block: blocks.count - 1)
                if line.kind == .added { right.append(new) } else { left.append(new) }
                blocks[blocks.count - 1].left = blocks[blocks.count - 1].left.lowerBound..<left.count
                blocks[blocks.count - 1].right = blocks[blocks.count - 1].right.lowerBound..<right.count
            }
        }
        findMoves()
        for index in blocks.indices { describe(index) }
    }

    /// Both sides of an unfinished merge. What git joined on its own is the same in both.
    /// Aquí no hay diff: los bloques son los conflictos que marca el archivo, «actual» a la izquierda y «entrante» a la derecha.
    init(_ file: ConflictFile) {
        var next = 0
        func lines(_ data: Data, block: Int?) -> [Line] {
            var texts = String(decoding: data, as: UTF8.self).split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
            if texts.last?.isEmpty == true { texts.removeLast() }
            return texts.map { text in
                next += 1
                return Line(id: next, text: String(text), block: block)
            }
        }
        for segment in file.segments {
            switch segment {
            case .common(_, let data):
                let common = lines(data, block: nil)
                left += common
                right += common
            case .conflict(let conflict):
                let ours = lines(conflict.ours, block: blocks.count), theirs = lines(conflict.theirs, block: blocks.count)
                blocks.append(Block(id: blocks.count, left: left.count..<left.count + ours.count, right: right.count..<right.count + theirs.count, kind: .conflict))
                left += ours
                right += theirs
            }
        }
        for index in blocks.indices { markWords(index) }
    }

    /// Git takes the lines that only differ in spaces from the new version; the left has its own.
    /// Solo hace falta con «Ignorar espacios»: sin esto, la izquierda enseñaría los espacios de la derecha.
    mutating func showOwnSpaces(of old: Data) {
        var texts = String(decoding: old, as: UTF8.self).split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        if texts.last?.isEmpty == true { texts.removeLast() }
        guard texts.count == left.count else { return }
        for (index, text) in texts.enumerated() where left[index].block == nil {
            left[index] = Line(id: left[index].id, text: String(text))
        }
    }

    /// Las líneas de los dos lados de un bloque, para pedirle a git que aplique solo esas.
    func lines(of block: Block) -> Set<DiffLine.ID> { Set(left[block.left].map(\.id) + right[block.right].map(\.id)) }

    struct Place: Hashable, Sendable {
        let isLeft: Bool
        let line: Int
    }

    /// Lines with a text, from top to bottom. What both have the same is found once, on the right.
    func places(of text: String, in layout: ComparisonLayout) -> [Place] {
        guard !text.isEmpty else { return [] }
        func find(_ lines: [Line], isLeft: Bool) -> [Place] {
            lines.indices.filter { (!isLeft || lines[$0].block != nil) && lines[$0].text.localizedCaseInsensitiveContains(text) }
                .map { Place(isLeft: isLeft, line: $0) }
        }
        return (find(left, isLeft: true) + find(right, isLeft: false))
            .map { ($0, layout.position(ofLine: $0.line, isLeft: $0.isLeft)) }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// Lines that did not change are commented on the right, wherever they are chosen.
    func commentPlace(_ place: Place) -> Place {
        guard place.isLeft, left.indices.contains(place.line), left[place.line].block == nil, let other = otherLine(of: place) else { return place }
        return Place(isLeft: false, line: other)
    }

    /// Where the same line is in the other version, if it did not change.
    func otherLine(of place: Place) -> Int? {
        let (own, other) = place.isLeft ? (left, right) : (right, left)
        guard own.indices.contains(place.line), own[place.line].block == nil else { return nil }
        let id = own[place.line].id
        return other.firstIndex { $0.id == id }
    }

    /// Whether a line is in the diff that git makes by default, which adds three lines around each change.
    func isNearChange(_ place: Place) -> Bool {
        blocks.contains {
            let range = place.isLeft ? $0.left : $0.right
            return range.lowerBound - 3 <= place.line && place.line < range.upperBound + 3
        }
    }

    func count(_ kind: Kind) -> Int { blocks.count { $0.kind == kind } }

    /// Decide de qué tipo es un bloque. Nace como modificado, y aquí pasa a movido, añadido o eliminado si toca.
    private mutating func describe(_ index: Int) {
        let block = blocks[index]
        let lines = left[block.left] + right[block.right]
        if lines.contains(where: { $0.movedTo != nil }), lines.allSatisfy({ $0.movedTo != nil || $0.text.allSatisfy(\.isWhitespace) }) {
            blocks[index].kind = .moved
        } else if block.left.isEmpty {
            blocks[index].kind = .added
        } else if block.right.isEmpty {
            blocks[index].kind = .removed
        }
        markWords(index)
    }

    /// Marca las palabras que cambian. Compara la primera línea de la izquierda con la primera de la derecha, y así sucesivamente.
    private mutating func markWords(_ index: Int) {
        let block = blocks[index]
        // In a rewrite of thousands of lines, comparing words says nothing and takes long.
        guard block.left.count + block.right.count < 2000 else { return }
        for (old, new) in zip(block.left, block.right) where left[old].movedTo == nil && right[new].movedTo == nil {
            guard let changes = WordDiff.changes(left[old].text, right[new].text) else { continue }
            left[old].changes = changes.old
            right[new].changes = changes.new
        }
    }

    /// Looks for removed lines that appear, in the same order, in another place. As in git, a run needs
    /// 20 letters or digits, because loose braces and short lines are everywhere.
    ///
    /// Primero apunta dónde está cada línea nueva de la derecha. Después recorre las quitadas de la izquierda: busca
    /// dónde aparece cada una y cuántas de las siguientes coinciden también, y se queda con la racha más larga.
    /// No cuenta el sangrado, porque al mover código suele cambiar.
    private mutating func findMoves() {
        func key(_ line: Line) -> String { line.text.trimmingCharacters(in: .whitespaces) }
        var places: [String: [Int]] = [:]
        for (index, line) in right.enumerated() where line.block != nil {
            let key = key(line)
            if !key.isEmpty { places[key, default: []].append(index) }
        }
        guard !places.isEmpty else { return }
        var old = 0
        while old < left.count {
            guard left[old].block != nil, let candidates = places[key(left[old])] else { old += 1; continue }
            var best = (start: 0, length: 0, letters: 0)
            // Como mucho 64 sitios: una línea muy repetida haría esto lentísimo.
            for start in candidates.prefix(64) where right[start].movedTo == nil && right[start].block != left[old].block {
                var length = 0, letters = 0
                while old + length < left.count, start + length < right.count,
                      left[old + length].block == left[old].block, right[start + length].block == right[start].block,
                      right[start + length].movedTo == nil {
                    let text = key(left[old + length])
                    guard text == key(right[start + length]) else { break }
                    letters += text.count { $0.isLetter || $0.isNumber }
                    length += 1
                }
                if letters > best.letters { best = (start, length, letters) }
            }
            guard best.letters >= 20 else { old += 1; continue }
            for offset in 0..<best.length {
                left[old + offset].movedTo = best.start + offset
                right[best.start + offset].movedTo = old + offset
            }
            moves.append(Move(left: old..<old + best.length, right: best.start..<best.start + best.length))
            old += best.length
        }
    }
}

/// What to take from each block when joining both versions. Taking both puts the left one first.
struct MergeChoice: Equatable, Sendable {
    var left = false
    var right = true

    static let onlyLeft = MergeChoice(left: true, right: false)
}

extension Comparison {
    /// Una línea del archivo combinado, y de qué lado viene.
    struct ResultLine: Identifiable, Equatable, Sendable {
        let id: DiffLine.ID
        let text: String
        let block: Int?
        let isLeft: Bool
    }

    /// The joined file as it is shown. Blocks without a choice stay as on the right, and conflicts as a line that asks for one.
    func result(_ choices: [Block.ID: MergeChoice]) -> [ResultLine] {
        var lines: [ResultLine] = [], next = 0
        func add(_ source: [Line], _ range: Range<Int>, isLeft: Bool) {
            lines += source[range].map { ResultLine(id: $0.id, text: $0.text, block: $0.block, isLeft: isLeft) }
        }
        for block in blocks {
            add(right, next..<block.right.lowerBound, isLeft: false)
            next = block.right.upperBound
            if block.kind == .conflict, choices[block.id] == nil {
                lines.append(ResultLine(id: -1 - block.id, text: tr("Conflicto \(block.id + 1): elige un lado"), block: block.id, isLeft: false))
                continue
            }
            let choice = choices[block.id] ?? MergeChoice()
            if choice.left { add(left, block.left, isLeft: true) }
            if choice.right { add(right, block.right, isLeft: false) }
        }
        add(right, next..<right.count, isLeft: false)
        return lines
    }

    /// The same, with the exact bytes of each version.
    ///
    /// No usa el texto que se ve, sino los bytes del diff. Así se conservan los finales de línea de Windows, los
    /// caracteres que no son UTF-8 y si el archivo acababa o no con un salto de línea.
    func merged(_ diff: FileDiff, _ choices: [Block.ID: MergeChoice]) -> Data {
        let kept = Set(result(choices).map(\.id))
        var data = Data(), keptPrevious = false, owesNewline = false
        for line in diff.hunks.lazy.flatMap(\.lines) {
            // Es el aviso de git «No newline at end of file», y se refiere a la línea anterior: se le quita el salto.
            // Si después viene otra línea, hay que devolvérselo, o quedarían las dos pegadas.
            if line.kind == .note {
                if keptPrevious { owesNewline = true; data.removeLast() }
                continue
            }
            keptPrevious = kept.contains(line.id)
            guard keptPrevious else { continue }
            if owesNewline { data.append(0x0a); owesNewline = false }
            // El primer carácter es la marca del diff (espacio, + o -), no parte del archivo.
            data += line.raw.dropFirst()
            data.append(0x0a)
        }
        return data
    }
}

extension ConflictFile {
    /// With what was chosen for each block, in order.
    /// Devuelve `nil` si queda algún conflicto sin elegir.
    func resolved(_ choices: [Comparison.Block.ID: MergeChoice]) -> Data? {
        var file = self
        for (index, conflict) in conflicts.enumerated() {
            guard let choice = choices[index], choice.left || choice.right else { return nil }
            file.resolve(conflict.id, with: choice.left ? choice.right ? .oursThenTheirs : .ours : .theirs)
        }
        return file.resolved
    }
}

/// Where each line goes on screen. Both versions share one scroll: what is equal moves together, and where they
/// differ in length the longer one sets the pace, so what follows is always face to face.
///
/// Ejemplo: un bloque tiene 2 líneas a la izquierda y 10 a la derecha. En el scroll ocupa 10. Mientras se recorre, la
/// derecha avanza a su ritmo y la izquierda cinco veces más despacio, y las dos llegan a la vez al final del bloque.
struct ComparisonLayout: Equatable, Sendable {
    static let lineHeight = 18.0

    /// Un tramo del archivo, igual o cambiado. `start` y `length` son su sitio en el scroll común; los demás, su sitio en
    /// cada versión. Todo en puntos, no en líneas.
    private struct Segment: Equatable { let start, length, left, leftLength, right, rightLength: Double }
    private var segments: [Segment] = []
    private(set) var height = 0.0
    /// Where each block starts.
    private(set) var starts: [Double] = []
    private(set) var lengths: [Double] = []

    init(_ comparison: Comparison) {
        var left = 0, right = 0
        func add(_ leftCount: Int, _ rightCount: Int) {
            let length = Double(max(leftCount, rightCount)) * Self.lineHeight
            guard length > 0 else { return }
            segments.append(Segment(start: height, length: length,
                                    left: Double(left) * Self.lineHeight, leftLength: Double(leftCount) * Self.lineHeight,
                                    right: Double(right) * Self.lineHeight, rightLength: Double(rightCount) * Self.lineHeight))
            height += length
            left += leftCount
            right += rightCount
        }
        for block in comparison.blocks {
            add(block.left.lowerBound - left, block.right.lowerBound - right)
            starts.append(height)
            add(block.left.count, block.right.count)
            lengths.append(height - starts.last!)
        }
        add(comparison.left.count - left, comparison.right.count - right)
    }

    /// How far down each version is drawn when `position` is the point being read.
    ///
    /// Busca el tramo que contiene ese punto y qué parte de él se ha recorrido (`part`, de 0 a 1). Con eso sabe qué altura
    /// de cada versión toca leer, y devuelve lo que falta para que las dos queden en el mismo punto de la pantalla.
    func offsets(at position: Double) -> (left: Double, right: Double) {
        guard let last = segments.last, position > 0 else { return (0, 0) }
        // Búsqueda por mitades, porque esto se calcula en cada movimiento del scroll.
        var low = 0, high = segments.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if segments[middle].start <= position { low = middle } else { high = middle - 1 }
        }
        let segment = position >= height ? last : segments[low]
        let part = min((position - segment.start) / segment.length, 1), point = min(position, height)
        return (point - segment.left - part * segment.leftLength, point - segment.right - part * segment.rightLength)
    }

    /// The point being read: a bit above the middle of the screen, but the top at the start of the file and
    /// the bottom at its end, so there both versions are level.
    func reading(scroll: Double, visible: Double, total: Double) -> Double {
        let limit = total - visible
        guard limit > 0 else { return 0 }
        let y = min(max(scroll, 0), limit)
        if limit <= visible { return y * total / limit }
        return y + max(min(y, visible * 0.35), visible - (limit - y))
    }

    /// The opposite: where to scroll to read a point.
    /// No hay una fórmula directa, así que prueba por mitades hasta dar con el sitio; 40 pasos sobran para acertar.
    func scroll(toRead position: Double, visible: Double, total: Double) -> Double {
        var low = 0.0, high = max(total - visible, 0)
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if reading(scroll: middle, visible: visible, total: total) < position { low = middle } else { high = middle }
        }
        return high
    }

    /// The point where a line is being read.
    func position(ofLine line: Int, isLeft: Bool) -> Double {
        let y = Double(line) * Self.lineHeight
        guard let segment = segments.last(where: { isLeft ? $0.left <= y && $0.leftLength > 0 : $0.right <= y && $0.rightLength > 0 }) else { return 0 }
        let (start, length) = isLeft ? (segment.left, segment.leftLength) : (segment.right, segment.rightLength)
        return segment.start + (y - start) / length * segment.length
    }

    /// The block being read, or the last one before it.
    func block(at position: Double) -> Int? { starts.lastIndex { $0 <= position + 1 } }
}

extension GitClient {
    /// Pide a git el archivo entero, no solo los cambios, y lo prepara para enseñarlo cara a cara.
    func wholeDiff(_ selection: FileSelection, ignoresWhitespace: Bool) async throws -> (FileDiff, Comparison) {
        let diff = try await diff(selection, options: DiffOptions(ignoresWhitespace: ignoresWhitespace, contextLines: DiffOptions.wholeFile))
        let old = ignoresWhitespace && !diff.hunks.isEmpty ? await versions(of: selection).old : nil
        return (diff, await Task.detached {
            var comparison = Comparison(diff)
            if let old { comparison.showOwnSpaces(of: old) }
            return comparison
        }.value)
    }
}
