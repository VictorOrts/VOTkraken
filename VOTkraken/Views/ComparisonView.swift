import SwiftUI

// CÓMO FUNCIONA TENTÁCULO
//
// Enseña las dos versiones de un archivo, enteras y cara a cara. Se reparte en tres archivos:
//
//   Git/Comparison.swift               Los cálculos: qué cambia, qué se ha movido, cómo se combina y a qué altura
//                                      va cada línea. No dibuja nada, así que se prueba sin abrir la app.
//   Views/ComparisonView.swift         La pantalla (este archivo).
//   App/RepositoryStore+Compare.swift  Lo que toca el disco o git: preparar, recuperar, guardar y deshacer.
//
// El recorrido desde que se abre:
//
//   1. `RepositoryStore.compare` elige el archivo y pone `isComparing`; `RepositoryView` enseña esta vista.
//   2. `load()` pide a git el diff con el archivo entero y lo convierte en una `Comparison`: las líneas de cada
//      lado y los bloques que cambian. Si hay un conflicto, lee los marcadores del propio archivo.
//   3. `ComparisonLayout` calcula a qué altura va cada línea para que lo igual quede siempre enfrentado.
//   4. `panes` lo dibuja: izquierda, curvas, derecha y mapa. Encima va un scroll transparente que mueve todo.
//
// Tres palabras que se repiten en el código:
//
//   Bloque    Un trozo seguido que cambia. Se numeran desde 0; `current` es el que está resaltado.
//   Elección  (`MergeChoice`) Qué lados se cogen de un bloque al combinar.
//   Lugar     (`Comparison.Place`) Una línea concreta de un lado, contando desde 0.
//
// Hay tres modos: comparar (con flechas para copiar cambios, si se puede), combinar (⌘S guarda el resultado)
// y resolver un conflicto, que es combinar con todos los bloques pendientes de elegir.
/// Both versions of a file, whole and face to face, with curves that join what changed.
struct ComparisonView: View {
    let store: RepositoryStore
    let selection: FileSelection

    /// Todo lo calculado de un archivo. Se cambia de una vez, así la pantalla nunca mezcla datos de dos archivos.
    private struct Loaded {
        let selection: FileSelection
        let diff: FileDiff
        let comparison: Comparison
        let layout: ComparisonLayout
        /// Wide enough for the longest line.
        let textWidth: Double
        let ignoresWhitespace: Bool
        /// Whether the result can be written by hand.
        let isUTF8: Bool
        var conflict: ConflictFile?
        /// What both branches started from.
        var base: ConflictBase?
        /// Comments and strings that go on from the line above.
        let leftStates, rightStates: [DiffLine.ID: SyntaxHighlighter.State]
    }

    /// De qué depende la comparación. Si algo de esto cambia, SwiftUI cancela la carga en curso y llama otra vez a `load()`.
    private struct Source: Equatable {
        let selection: FileSelection
        let diff: FileDiff?
        let ignoresWhitespace: Bool
    }

    @State private var loaded: Loaded?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    /// `nil` goes straight to the place.
    private var movement: Animation? { reducesMotion ? nil : .snappy(duration: 0.3) }
    @State private var failure: String?
    /// Cuánto se ha desplazado la pantalla. `position` es lo contrario: sirve para pedirle al scroll que se mueva.
    @State private var scroll = CGPoint.zero
    @State private var position = ScrollPosition()
    /// What the window's sidebar takes from the scroll, as `contentInsets`.
    @State private var insets = CGPoint.zero
    /// Distingue el scroll de la persona del que hace la app al saltar a un cambio. Solo con el primero se recalcula `current`.
    @State private var isUserScrolling = false
    /// El bloque resaltado.
    @State private var current: Int?
    @State private var viewport = CGSize.zero
    /// Lo elegido en cada bloque al combinar. Un bloque que no está aquí se queda como en la derecha o, si es un
    /// conflicto, sigue pendiente.
    @State private var choices: [Int: MergeChoice] = [:]
    /// The result once the user writes on it.
    @State private var edited: String?
    @State private var isFinding = false
    @State private var query = ""
    /// Las líneas que encuentra la búsqueda, y por cuál de ellas se va.
    @State private var places: [Comparison.Place] = []
    @State private var place: Int?
    @AppStorage("compare.showsComments") private var showsComments = true
    /// The line being commented.
    @State private var commenting: Comparison.Place?
    @AppStorage("compare.showsOriginal") private var showsOriginal = true
    @AppStorage("compare.ignoresWhitespace") private var ignoresWhitespace = false

    private var isReview: Bool { store.review?.source == selection.source }

    /// En puntos: el ancho de la franja de las curvas, del mapa y de los números de línea, y el hueco tras la última línea.
    private static let gutter = 64.0, map = 16.0, numbers = 66.0, bottom = 40.0

    private func total(_ loaded: Loaded) -> Double { max(loaded.layout.height + Self.bottom, viewport.height) }
    /// Pasa de «cuánto se ha desplazado» a «qué punto del archivo se está leyendo». Lo explica `ComparisonLayout.reading`.
    private func reading(_ y: Double, _ loaded: Loaded) -> Double {
        loaded.layout.reading(scroll: y, visible: viewport.height, total: total(loaded))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if isFinding { findBar }
            Theme.border.frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
        .task(id: Source(selection: selection, diff: store.diff, ignoresWhitespace: ignoresWhitespace)) { await load() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comparador")
    }

    /// Lee el archivo y prepara todo lo que se dibuja. Se llama al abrir, al cambiar de archivo y cuando el diff
    /// cambia, por ejemplo después de preparar un bloque.
    private func load() async {
        guard store.diff != nil else { return } // The file is still being read.
        do {
            let ignores = ignoresWhitespace, advance = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular).maximumAdvancement.width
            var conflict: ConflictFile?, base: ConflictBase?, diff = FileDiff(Data()), comparison: Comparison
            if selection.file.kind == .conflicted {
                guard let file = ConflictFile(try store.client.readFile(selection.file.path)) else {
                    throw GitError(command: "", message: tr("El archivo es binario o ya no contiene marcadores de conflicto."))
                }
                (conflict, comparison) = (file, Comparison(file))
                // Only a help: without it the conflict can still be resolved.
                base = try? await store.client.conflictBase(of: selection.file.path, comparison)
            } else {
                (diff, comparison) = try await store.client.wholeDiff(selection, ignoresWhitespace: ignores)
            }
            // Medir y colorear un archivo largo tarda, así que se hace fuera del hilo de la interfaz.
            let result = await Task.detached { [conflict, base, diff, comparison] in
                // La línea más larga decide cuánto se puede ir hacia la derecha. Un tabulador ocupa hasta 8 columnas.
                let columns = (comparison.left + comparison.right).map { min($0.text.utf16.count + $0.text.count { $0 == "\t" } * 7, 2000) }.max() ?? 0
                let highlighter = SyntaxHighlighter(fileName: selection.file.fileName)
                func states(_ lines: [Comparison.Line]) -> [DiffLine.ID: SyntaxHighlighter.State] { highlighter?.states(lines.map { ($0.id, $0.text) }) ?? [:] }
                return Loaded(selection: selection, diff: diff, comparison: comparison, layout: ComparisonLayout(comparison),
                              textWidth: Double(columns) * advance + 24, ignoresWhitespace: ignores,
                              isUTF8: conflict?.isUTF8 ?? diff.hunks.allSatisfy { $0.lines.allSatisfy { String(data: Data($0.raw), encoding: .utf8) != nil } }, conflict: conflict, base: base,
                              leftStates: states(comparison.left), rightStates: states(comparison.right))
            }.value
            guard !Task.isCancelled else { return }
            // Si es el mismo archivo recargado, se conserva el sitio. Si es otro, se empieza por su primer cambio.
            let isNew = loaded?.selection != selection
            loaded = result
            choices = [:] // Blocks are numbered again.
            commenting = nil
            edited = nil
            find()
            if !canMerge(result) { store.isMerging = false }
            failure = nil
            if isNew {
                current = nil
                scroll = .zero
                scrollTo(0)
                if !comparison.blocks.isEmpty { go(to: 0, in: result, animated: false) }
            } else if let index = current {
                current = comparison.blocks.isEmpty ? nil : min(index, comparison.blocks.count - 1)
            }
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    // MARK: Moving around

    /// Salta a un bloque y lo resalta.
    private func go(to index: Int, in loaded: Loaded, animated: Bool = true) {
        guard loaded.comparison.blocks.indices.contains(index) else { return }
        current = index
        let start = loaded.layout.starts[index]
        // What is in sight from the top needs no scrolling.
        let y = start < viewport.height * 0.35 ? 0 : loaded.layout.scroll(toRead: start, visible: viewport.height, total: total(loaded))
        if animated {
            withAnimation(movement) { scrollTo(y) }
        } else {
            scrollTo(y)
        }
    }

    /// Up or down only. `scrollTo(y:)` also moves sideways, to an origin hidden by the sidebar.
    private func scrollTo(_ y: Double) {
        position.scrollTo(point: CGPoint(x: max(scroll.x, 0) - insets.x, y: y - insets.y))
    }

    /// El scroll avisa aquí de cada movimiento. Al bajar o subir a mano, el bloque resaltado es el que se está leyendo.
    private func scrolled(to point: CGPoint) {
        let movesDown = abs(point.y - scroll.y) > 0.5
        scroll = point
        guard isUserScrolling, movesDown, let loaded, !loaded.comparison.blocks.isEmpty else { return }
        current = loaded.layout.block(at: reading(point.y, loaded)) ?? 0
    }

    /// Cambio anterior (-1) o siguiente (+1).
    private func jump(_ offset: Int) {
        guard let loaded, !loaded.comparison.blocks.isEmpty else { return }
        go(to: min(max((current ?? -1) + offset, 0), loaded.comparison.blocks.count - 1), in: loaded)
    }

    // MARK: Searching

    /// Busca otra vez desde cero: al escribir y al recargar el archivo.
    private func find() {
        places = loaded.map { $0.comparison.places(of: query, in: $0.layout) } ?? []
        place = nil
    }

    /// Va al resultado siguiente o al anterior. Después del último vuelve al primero.
    private func findNext(_ offset: Int) {
        guard let loaded, !places.isEmpty else { return }
        let next = place.map { ($0 + offset + places.count) % places.count } ?? 0
        place = next
        let start = loaded.layout.position(ofLine: places[next].line, isLeft: places[next].isLeft)
        current = loaded.layout.block(at: start) ?? 0
        withAnimation(movement) {
            scrollTo(loaded.layout.scroll(toRead: start, visible: viewport.height, total: total(loaded)))
        }
    }

    private var findBar: some View {
        FindBar(query: $query, count: places.count, current: place, move: findNext, close: stopFinding)
            .onChange(of: query) { find() }
    }

    private func stopFinding() {
        isFinding = false
        query = ""
        find()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Label("Tentáculo", systemImage: "arrow.left.arrow.right.square.fill").font(.headline).foregroundStyle(Theme.accent).fixedSize()
            Theme.border.frame(width: 1, height: 18)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(selection.file.fileName).font(.headline).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Text(details.left != nil && selection.file.originalPath == nil ? "" : selection.file.directory).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .help(selection.file.path)
            files
            Spacer()
            if let comparison = loaded?.comparison { legend(comparison) }
            Spacer()
            if loaded?.comparison.blocks.isEmpty == false { changes }
            Toggle("Buscar", systemImage: "magnifyingglass", isOn: Binding(get: { isFinding }, set: { if $0 { isFinding = true } else { stopFinding() } }))
                .toggleStyle(.button).labelStyle(.iconOnly).keyboardShortcut("f").help("Buscar en las dos versiones (⌘F)")
                .disabled(loaded?.comparison.blocks.isEmpty != false)
            if isReview, let loaded, !loaded.comparison.blocks.isEmpty {
                Toggle(isOn: $showsComments) { Label("Comentarios · \(commentCount)", systemImage: "text.bubble") }
                    .toggleStyle(.button).labelStyle(.titleAndIcon).help("Comentarios de este archivo")
            }
            if loaded?.conflict != nil {
                Toggle("Original", systemImage: "clock.arrow.circlepath", isOn: $showsOriginal)
                    .toggleStyle(.button).labelStyle(.titleAndIcon).help("Ver cómo era antes de que cambiaran las dos ramas")
            }
            if let loaded, canMerge(loaded) {
                Toggle("Combinar", systemImage: "arrow.triangle.merge", isOn: Binding(get: { store.isMerging }, set: { isOn in
                    leave { store.isMerging = isOn; choices = [:]; edited = nil }
                }))
                    .toggleStyle(.button).labelStyle(.titleAndIcon)
                    .help("Elegir qué coger de cada lado y guardar el resultado")
            }
            Menu("Opciones", systemImage: "slider.horizontal.3") {
                Toggle("Ignorar espacios", isOn: $ignoresWhitespace).disabled(loaded?.conflict != nil)
                if let loaded, let current, loaded.comparison.blocks.indices.contains(current) {
                    let block = loaded.comparison.blocks[current]
                    Divider()
                    Button("Copiar el cambio de la izquierda") { copy(loaded.comparison.left[block.left]) }.disabled(block.left.isEmpty)
                    Button("Copiar el cambio de la derecha") { copy(loaded.comparison.right[block.right]) }.disabled(block.right.isEmpty)
                }
            }
            .menuIndicator(.hidden).labelStyle(.iconOnly).fixedSize().help("Opciones de la comparación")
            Button("Cerrar comparación", systemImage: "xmark") { if isFinding { stopFinding() } else { leave { store.closeComparison() } } }
                .keyboardShortcut(.cancelAction).labelStyle(.iconOnly).help("Volver (Esc)")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Theme.panel)
    }

    /// What was written by hand is nowhere else. What was chosen takes one click to choose again.
    private func leave(_ action: @escaping @MainActor () -> Void) {
        guard edited != nil else { return action() }
        store.confirmation = Confirmation(title: tr("¿Salir sin guardar?"), message: tr("Se perderá lo que has escrito en el resultado."),
                                          button: tr("Salir sin guardar")) { action() }
    }

    private func copy(_ lines: ArraySlice<Comparison.Line>) { ExternalApp.copy(lines.map(\.text).joined(separator: "\n")) }

    /// Las flechas para pasar de un archivo a otro sin salir.
    @ViewBuilder
    private var files: some View {
        let all = store.filesToCompare
        if all.count > 1, let index = all.firstIndex(of: selection) {
            HStack(spacing: 4) {
                Button("Archivo anterior", systemImage: "chevron.left") { leave { Task { await store.compareNext(-1) } } }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(index == 0).help("Archivo anterior (⌥⌘←)")
                Text("\(index + 1) de \(all.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                Button("Archivo siguiente", systemImage: "chevron.right") { leave { Task { await store.compareNext(1) } } }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(index == all.count - 1).help("Archivo siguiente (⌥⌘→)")
            }
            .labelStyle(.iconOnly).controlSize(.small)
        }
    }

    private var changes: some View {
        let count = loaded?.comparison.blocks.count ?? 0
        return HStack(spacing: 4) {
            Button("Cambio anterior", systemImage: "arrow.up") { jump(-1) }
                .keyboardShortcut(.upArrow).disabled((current ?? 0) == 0).help("Cambio anterior (⌘↑)")
            Text(current.map { tr("Cambio \($0 + 1) de \(count)") } ?? tr("Cambios: \(count)"))
                .font(.caption.monospacedDigit()).fixedSize().frame(minWidth: 86)
            Button("Cambio siguiente", systemImage: "arrow.down") { jump(1) }
                .keyboardShortcut(.downArrow).disabled(count == 0 || current == count - 1).help("Cambio siguiente (⌘↓)")
        }
        .labelStyle(.iconOnly)
    }

    /// Says what each colour means, only for those in this file.
    private func legend(_ comparison: Comparison) -> some View {
        HStack(spacing: 6) {
            ForEach([Comparison.Kind.conflict, .changed, .added, .removed, .moved], id: \.self) { kind in
                let count = kind == .moved ? comparison.moves.count : comparison.count(kind)
                if count > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: kind.symbol).font(.caption2.bold())
                        Text("\(count) \(kind.title(count))").font(.caption)
                    }
                    .foregroundStyle(kind.color)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(kind.color.opacity(0.16), in: .capsule)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .fixedSize()
    }

    // MARK: Content

    /// Decide qué se enseña: un error, un aviso (binario, demasiado grande o sin cambios) o la comparación. Al combinar,
    /// la ventana se parte en dos: arriba las versiones y abajo el resultado.
    @ViewBuilder
    private var content: some View {
        if let failure {
            ContentUnavailableView("No se ha podido comparar", systemImage: "exclamationmark.triangle", description: Text(failure))
        } else if let loaded, loaded.selection == selection {
            if loaded.diff.isBinary, ImageDiffView.supports(selection.file.path) {
                ImageDiffView(store: store, selection: selection)
            } else if loaded.diff.isBinary {
                ContentUnavailableView("Archivo binario", systemImage: "doc.zipper")
            } else if loaded.diff.isTooLarge {
                ContentUnavailableView("Archivo demasiado grande", systemImage: "doc.text.magnifyingglass")
            } else if loaded.comparison.blocks.isEmpty {
                ContentUnavailableView("Sin cambios de contenido", systemImage: "equal.circle")
            } else {
                VStack(spacing: 0) {
                    names
                    if isChoosing(loaded) {
                        VSplitView {
                            panes(loaded).frame(minHeight: 160, idealHeight: 420, maxHeight: .infinity)
                            HSplitView {
                                if loaded.conflict != nil, showsOriginal {
                                    OriginalPane(base: loaded.base, current: current, highlighter: SyntaxHighlighter(fileName: selection.file.fileName))
                                        .frame(minWidth: 240, idealWidth: 380, maxWidth: 460)
                                }
                                MergeResult(store: store, comparison: loaded.comparison, fileName: selection.file.fileName,
                                            states: (loaded.leftStates, loaded.rightStates), sides: sides, isConflict: loaded.conflict != nil, isUTF8: loaded.isUTF8, current: current, choices: $choices, edited: $edited,
                                            output: { output(loaded) }, save: { await save(loaded) })
                                    .frame(minWidth: 460, maxWidth: .infinity)
                            }
                                .frame(minHeight: 180, idealHeight: 260, maxHeight: .infinity)
                        }
                    } else {
                        // Not a split view: this one closes and opens without losing the place.
                        HStack(spacing: 0) {
                            panes(loaded)
                            if isReview, showsComments {
                                Theme.border.frame(width: 1)
                                commentsPane(loaded).frame(width: 320)
                            }
                        }
                    }
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Cómo se llama cada lado, según de dónde sale la comparación.
    private var sides: (left: String, right: String) {
        if let first = loaded?.conflict?.conflicts.first { return (tr("Actual · \(first.oursLabel)"), tr("Entrante · \(first.theirsLabel)")) }
        return switch selection.source {
        case .files(let left, let right): (Self.name(left), Self.name(right))
        case .unstaged: (selection.file.kind == .untracked ? tr("No existía") : tr("Preparado"), tr("Tu archivo"))
        case .staged: (tr("Último commit"), tr("Preparado"))
        case .commit(let hash): (tr("Antes"), String(hash.prefix(7)))
        case .range(let base, let head): (Self.short(base), Self.short(head))
        }
    }

    /// Lo que va junto al nombre: la carpeta al comparar dos archivos sueltos, o las rutas si el archivo cambió de nombre.
    private var details: (left: String?, right: String?) {
        if case .files(let left, let right) = selection.source {
            func folder(_ file: URL) -> String { (file.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
            return (folder(left), folder(right))
        }
        return selection.file.originalPath.map { ($0, selection.file.path) } ?? (nil, nil)
    }

    private static func name(_ file: URL) -> String { file.path == "/dev/null" ? tr("No existe") : file.lastPathComponent }

    private static func short(_ revision: String) -> String {
        revision.count == 40 && revision.allSatisfy(\.isHexDigit) ? String(revision.prefix(7)) : revision
    }

    private var names: some View {
        HStack(spacing: 0) {
            name(sides.left, detail: details.left)
            Color.clear.frame(width: Self.gutter)
            name(sides.right, detail: details.right)
            Color.clear.frame(width: Self.map + (isReview && showsComments ? 321 : 0))
        }
        .frame(height: 26)
        .background(Theme.raised)
    }

    private func name(_ title: String, detail: String?) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption.bold()).lineLimit(1).truncationMode(.middle).layoutPriority(1)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// El corazón de la pantalla.
    ///
    /// Los dos lados no tienen scroll propio. Hay uno solo, transparente y encima de todo; con su posición se calcula
    /// cuánto se mueve cada versión. Si a un lado le faltan líneas, ese lado espera mientras el otro avanza, y así lo
    /// que viene después vuelve a quedar enfrentado.
    ///
    /// `left` y `right` son la altura en pantalla a la que empieza cada versión. Suelen ser negativas, porque el
    /// principio del archivo queda por encima de lo que se ve. Todo lo demás se coloca a partir de ellas.
    private func panes(_ loaded: Loaded) -> some View {
        GeometryReader { geometry in
            let size = geometry.size
            let pane = max((size.width - Self.gutter - Self.map) / 2, 0)
            let offsets = loaded.layout.offsets(at: reading(scroll.y, loaded))
            let left = offsets.left - scroll.y, right = offsets.right - scroll.y
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    side(loaded, loaded.comparison.left, isLeft: true, y: left, size: CGSize(width: pane, height: size.height))
                    Connectors(comparison: loaded.comparison, current: current, left: left, right: right)
                        .frame(width: Self.gutter, height: size.height).background(Theme.panel)
                    side(loaded, loaded.comparison.right, isLeft: false, y: right, size: CGSize(width: pane, height: size.height))
                }
                .accessibilityElement(children: .contain)
                // Transparent and on top, so one scroll moves both versions wherever the pointer is.
                ScrollView([.vertical, .horizontal]) {
                    Color.clear
                        .frame(width: pane * 2 + Self.gutter + max(loaded.textWidth - (pane - Self.numbers), 0),
                               height: max(loaded.layout.height + Self.bottom, size.height))
                        .contentShape(.rect)
                        .onTapGesture { select(at: CGPoint(x: $0.x - scroll.x, y: $0.y - scroll.y), pane: pane, left: left, right: right, in: loaded) }
                }
                .scrollPosition($position)
                // The window's sidebar counts as a margin of the scroll.
                .onScrollGeometryChange(for: CGPoint.self) {
                    CGPoint(x: $0.contentOffset.x + $0.contentInsets.leading, y: $0.contentOffset.y + $0.contentInsets.top)
                } action: { _, point in scrolled(to: point) }
                .onScrollGeometryChange(for: CGPoint.self) { CGPoint(x: $0.contentInsets.leading, y: $0.contentInsets.top) } action: { _, new in
                    insets = new
                    // Known only after the first jump.
                    if !isUserScrolling { scrollTo(max(scroll.y, 0)) }
                }
                .onScrollPhaseChange { _, phase in isUserScrolling = phase != .idle && phase != .animating }
                .frame(width: pane * 2 + Self.gutter, height: size.height)
                .accessibilityHidden(true)
                actions(loaded, left: left, right: right, height: size.height)
                    .frame(width: Self.gutter, height: size.height, alignment: .top).offset(x: pane)
                ComparisonMap(comparison: loaded.comparison, layout: loaded.layout, top: scroll.y, visible: size.height, current: current) { y in
                    isUserScrolling = true
                    scrollTo(max(y - size.height / 2, 0))
                }
                .frame(width: Self.map, height: size.height).offset(x: pane * 2 + Self.gutter)
            }
            .onAppear { viewport = size }
            .onChange(of: size) { viewport = size }
        }
        .clipped()
        // The first change waits until the height is known.
        .onChange(of: viewport.height == 0) { if let current { go(to: current, in: loaded, animated: false) } }
    }

    /// Uno de los lados. Solo construye las filas que se ven y unas pocas más, para que un archivo largo no vaya lento.
    /// Son dos capas: los fondos y números, que no se mueven hacia los lados, y el texto, que sí.
    private func side(_ loaded: Loaded, _ lines: [Comparison.Line], isLeft: Bool, y: Double, size: CGSize) -> some View {
        let height = ComparisonLayout.lineHeight, step = 24
        // In steps, so scrolling moves the rows without building them again.
        let first = max(Int(-y / height) / step * step - step, 0)
        let last = min((Int((size.height - y) / height) / step + 2) * step, lines.count)
        let range = first < last ? first..<last : 0..<0
        let highlighter = SyntaxHighlighter(fileName: selection.file.fileName)
        let highlighted = current.flatMap { loaded.comparison.blocks.indices.contains($0) ? loaded.comparison.blocks[$0] : nil }
        return ZStack(alignment: .topLeading) {
            RowBackgrounds(lines: Array(lines[range]), first: range.lowerBound, blocks: loaded.comparison.blocks, isLeft: isLeft,
                           current: highlighted.map { isLeft ? $0.left : $0.right },
                           found: place.map { places[$0] }.flatMap { $0.isLeft == isLeft ? $0.line : nil },
                           commented: commented(isLeft: isLeft))
                .equatable().offset(y: y + Double(range.lowerBound) * height)
            Color.clear.overlay(alignment: .topLeading) {
                RowTexts(lines: Array(lines[range]), first: range.lowerBound, blocks: loaded.comparison.blocks, isLeft: isLeft, highlighter: highlighter,
                         states: isLeft ? loaded.leftStates : loaded.rightStates,
                         dimmed: isChoosing(loaded) ? Set(loaded.comparison.blocks.map(\.id).filter { leavesOut($0, isLeft: isLeft, in: loaded) }) : [],
                         query: query)
                    .equatable().fixedSize().offset(x: -max(scroll.x, 0), y: y + Double(range.lowerBound) * height)
            }
            .clipped()
            .padding(.leading, Self.numbers)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    /// Un clic. Como el scroll transparente tapa las filas, hay que calcular la línea a partir de la altura.
    private func select(at point: CGPoint, pane: Double, left: Double, right: Double, in loaded: Loaded) {
        let isLeft = point.x < pane
        guard isLeft || point.x > pane + Self.gutter else { return }
        let line = Int((point.y - (isLeft ? left : right)) / ComparisonLayout.lineHeight)
        let lines = isLeft ? loaded.comparison.left : loaded.comparison.right
        guard lines.indices.contains(line) else { return }
        if let block = lines[line].block { current = block }
        // The number is where a line is commented, as in the diff.
        if isReview, point.x - (isLeft ? 0 : pane + Self.gutter) < Self.numbers { startComment(Comparison.Place(isLeft: isLeft, line: line), in: loaded) }
    }

    // MARK: Commenting

    // Solo en la revisión de una pull request. `threads` son los comentarios ya publicados y `drafts` los que aún no se
    // han enviado. El servidor numera las líneas desde 1 y `Place` desde 0: de ahí los -1 y +1 de esta parte.
    private var threads: [PublishedComment] {
        (store.conversation?.lineComments ?? []).filter { $0.inReplyToId == nil && $0.path == selection.file.path && $0.line != nil }
    }
    private var drafts: [ReviewComment] { store.draft.comments.filter { $0.path == selection.file.path } }
    private var commentCount: Int { drafts.count + threads.count }

    /// Las líneas que llevan el globo de comentario en un lado.
    private func commented(isLeft: Bool) -> Set<Int> {
        guard isReview else { return [] }
        let side: ReviewComment.Side = isLeft ? .LEFT : .RIGHT
        return Set(drafts.filter { $0.side == side }.map { $0.line - 1 } + threads.filter { $0.side == side.rawValue }.compactMap { $0.line.map { $0 - 1 } })
    }

    private func startComment(_ place: Comparison.Place, in loaded: Loaded) {
        showsComments = true
        commenting = loaded.comparison.commentPlace(place)
    }

    /// Lleva a la línea de un comentario.
    private func show(_ place: Comparison.Place, in loaded: Loaded) {
        guard (place.isLeft ? loaded.comparison.left : loaded.comparison.right).indices.contains(place.line) else { return }
        let start = loaded.layout.position(ofLine: place.line, isLeft: place.isLeft)
        current = loaded.layout.block(at: start) ?? 0
        withAnimation(movement) { scrollTo(loaded.layout.scroll(toRead: start, visible: viewport.height, total: total(loaded))) }
    }

    /// Una línea comentada, con todo lo que se ha dicho de ella.
    private struct Spot: Identifiable {
        let place: Comparison.Place
        var drafts: [ReviewComment] = []
        var threads: [PublishedComment] = []
        var id: Comparison.Place { place }
    }

    /// From the top of the file to its end.
    private func spots(_ loaded: Loaded) -> [Spot] {
        var found: [Comparison.Place: Spot] = [:]
        for draft in drafts {
            let place = Comparison.Place(isLeft: draft.side == .LEFT, line: draft.line - 1)
            found[place, default: Spot(place: place)].drafts.append(draft)
        }
        for thread in threads {
            let place = Comparison.Place(isLeft: thread.side == ReviewComment.Side.LEFT.rawValue, line: (thread.line ?? 1) - 1)
            found[place, default: Spot(place: place)].threads.append(thread)
        }
        return found.values.map { ($0, loaded.layout.position(ofLine: $0.place.line, isLeft: $0.place.isLeft)) }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private func title(_ place: Comparison.Place) -> String {
        place.isLeft ? tr("Línea \(place.line + 1), izquierda") : tr("Línea \(place.line + 1), derecha")
    }

    private func commentsPane(_ loaded: Loaded) -> some View {
        let spots = spots(loaded)
        return VStack(spacing: 0) {
            HStack {
                Text("Comentarios").font(.caption.bold())
                Spacer()
                if let current, loaded.comparison.blocks.indices.contains(current) {
                    Button("Comentar el cambio \(current + 1)") {
                        let block = loaded.comparison.blocks[current]
                        startComment(block.right.isEmpty ? .init(isLeft: true, line: block.left.lowerBound) : .init(isLeft: false, line: block.right.lowerBound), in: loaded)
                    }
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12).frame(height: 34).background(Theme.raised)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let commenting { editor(commenting, in: loaded) }
                    ForEach(spots) { spot in
                        VStack(alignment: .leading, spacing: 2) {
                            Button(title(spot.place)) { show(spot.place, in: loaded) }
                                .buttonStyle(.plain).font(.caption.bold()).foregroundStyle(Theme.accent).help("Ir a la línea")
                            ForEach(spot.threads) { PublishedThread(store: store, first: $0, indent: 0) }
                            ForEach(spot.drafts) { comment in CommentBubble(comment: comment, indent: 0) { store.deleteComment(comment.id) } }
                        }
                    }
                    if spots.isEmpty, commenting == nil {
                        Text("Pulsa el número de una línea para comentarla.").foregroundStyle(.secondary)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("comentarios")
    }

    @ViewBuilder
    private func editor(_ place: Comparison.Place, in loaded: Loaded) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title(place)).font(.caption.bold())
            // GitHub and the others reject the whole review if one comment is far from the changes.
            if store.review?.pullRequest != nil, !loaded.comparison.isNearChange(place) {
                Text("\(store.forgeName) solo admite comentarios junto a los cambios.").font(.callout).foregroundStyle(Theme.warning)
                Button("Entendido") { commenting = nil }.controlSize(.small)
            } else {
                CommentEditor(indent: 0) { text in
                    store.addComment(text, path: selection.file.path, line: place.line + 1, side: place.isLeft ? .LEFT : .RIGHT,
                                     otherLine: loaded.comparison.otherLine(of: place).map { $0 + 1 })
                    commenting = nil
                    return true
                } cancel: { commenting = nil }
                    .id(place)
            }
        }
    }

    // MARK: Joining both versions

    /// A conflict is always waiting for a choice.
    private func isChoosing(_ loaded: Loaded) -> Bool { store.isMerging || loaded.conflict != nil }

    /// Si el resultado deja fuera este lado del bloque, para dibujarlo atenuado. En un conflicto sin elegir no se atenúa nada.
    private func leavesOut(_ block: Int, isLeft: Bool, in loaded: Loaded) -> Bool {
        guard let choice = choices[block] ?? (loaded.conflict == nil ? MergeChoice() : nil) else { return false }
        return !(isLeft ? choice.left : choice.right)
    }

    /// `nil` while something is still to be chosen.
    /// Lo que se va a guardar. Manda lo escrito a mano; si no hay nada escrito, sale de lo elegido en cada bloque.
    private func output(_ loaded: Loaded) -> Data? {
        if let edited { return Data(edited.utf8) }
        return loaded.conflict.map { $0.resolved(choices) } ?? loaded.comparison.merged(loaded.diff, choices)
    }

    /// Combinar sin elegir nada (`[:]`) da la derecha tal como se leyó. Se pasa también, para no guardar si el archivo
    /// ha cambiado en el disco desde entonces.
    private func save(_ loaded: Loaded) async {
        guard let data = output(loaded) else { return }
        if let conflict = loaded.conflict {
            await store.save(data, resolving: conflict, to: selection.file.path)
        } else {
            await store.save(data, over: loaded.comparison.merged(loaded.diff, [:]))
        }
    }

    /// Both versions must exist, with every byte of them read.
    private func canMerge(_ loaded: Loaded) -> Bool {
        loaded.conflict == nil && [.modified, .renamed].contains(selection.file.kind) && !loaded.comparison.blocks.isEmpty && !loaded.ignoresWhitespace && !ignoresWhitespace
    }

    // MARK: Copying from one side to the other

    /// Only a plain change can be taken in parts, as when staging fragments.
    private func canCopy(_ loaded: Loaded) -> Bool {
        guard selection.file.kind == .modified, selection.file.originalPath == nil, !loaded.ignoresWhitespace, !ignoresWhitespace else { return false }
        return selection.source == .unstaged || selection.source == .staged
    }

    /// Los botones redondos sobre las curvas: marcas para elegir al combinar, o flechas para copiar. Cada pareja va a media
    /// altura entre los dos lados de su bloque, y solo se crean los que están cerca de la pantalla.
    @ViewBuilder
    private func actions(_ loaded: Loaded, left: Double, right: Double, height: Double) -> some View {
        if isChoosing(loaded) || canCopy(loaded) {
            let line = ComparisonLayout.lineHeight
            ZStack(alignment: .top) {
                Color.clear.allowsHitTesting(false)
                ForEach(loaded.comparison.blocks.filter {
                    left + right + Double($0.left.upperBound + $0.right.upperBound) * line > -2 * line
                        && left + right + Double($0.left.lowerBound + $0.right.lowerBound) * line < 2 * (height + line)
                }) { block in
                    let top = (left + right + Double(block.left.lowerBound + block.right.lowerBound) * line) / 2
                    let bottom = (left + right + Double(block.left.upperBound + block.right.upperBound) * line) / 2
                    // Long changes keep their buttons in sight.
                    let middle = min(max((top + bottom) / 2, min(20, bottom - line / 2)), max(height - 20, top + line / 2))
                    Group { if isChoosing(loaded) { picks(block, isConflict: loaded.conflict != nil).disabled(edited != nil) } else { arrows(block, loaded) } }.offset(y: middle - 10)
                }
            }
            .disabled(store.isBusy)
        }
    }

    /// Both, one or none.
    /// Los botones de combinar. Una pulsación añade o quita ese lado; con los dos, la izquierda va primero.
    private func picks(_ block: Comparison.Block, isConflict: Bool) -> some View {
        let start = isConflict ? MergeChoice(left: false, right: false) : MergeChoice(), choice = choices[block.id] ?? start
        return HStack(spacing: 6) {
            pick("chevron.left", choice.left, tr("Coger la izquierda en el cambio \(block.id + 1)"), block) { set(MergeChoice(left: !choice.left, right: choice.right), block, isConflict) }
            pick("chevron.right", choice.right, tr("Coger la derecha en el cambio \(block.id + 1)"), block) { set(MergeChoice(left: choice.left, right: !choice.right), block, isConflict) }
        }
        .frame(height: 20)
    }

    /// A conflict without any side is still a conflict: removing both is done by writing on the result.
    private func set(_ choice: MergeChoice, _ block: Comparison.Block, _ isConflict: Bool) {
        choices[block.id] = isConflict && !choice.left && !choice.right ? nil : choice
    }

    private func pick(_ symbol: String, _ isOn: Bool, _ label: String, _ block: Comparison.Block, _ change: @escaping () -> Void) -> some View {
        Button {
            current = block.id
            change()
        } label: {
            Image(systemName: isOn ? "checkmark" : symbol).font(.system(size: 10, weight: .bold))
                .foregroundStyle(isOn ? Theme.background : block.kind.color)
                .frame(width: 20, height: 20)
                .background(isOn ? block.kind.color : Theme.background, in: .circle)
                .overlay { Circle().strokeBorder(block.kind.color.opacity(0.7)) }
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label).accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Las flechas de copiar. La flecha apunta al lado que cambia:
    ///
    /// - Sin preparar: ← lleva el cambio a lo preparado; → devuelve a tu archivo lo que había a la izquierda.
    /// - Preparado: → lo quita de lo preparado, sin tocar tu archivo.
    private func arrows(_ block: Comparison.Block, _ loaded: Loaded) -> some View {
        HStack(spacing: 6) {
            if selection.source == .unstaged {
                arrow("arrow.left", tr("Preparar el cambio \(block.id + 1)"), help: tr("Llevar tu cambio a lo preparado"), block) {
                    await store.toggleStaging(loaded.comparison.lines(of: block), of: loaded.diff)
                }
                arrow("arrow.right", tr("Recuperar lo de la izquierda en el cambio \(block.id + 1)"), help: tr("Poner la versión de la izquierda en tu archivo"), block) {
                    await store.revert(loaded.comparison.lines(of: block), of: loaded.diff)
                }
            } else {
                arrow("arrow.right", tr("Quitar de lo preparado el cambio \(block.id + 1)"), help: tr("Quitar este cambio de lo preparado; tu archivo no se toca"), block) {
                    await store.toggleStaging(loaded.comparison.lines(of: block), of: loaded.diff)
                }
            }
        }
        .frame(height: 20)
    }

    private func arrow(_ symbol: String, _ label: String, help: String, _ block: Comparison.Block, _ action: @escaping () async -> Void) -> some View {
        Button {
            current = block.id
            Task { await action() }
        } label: {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
                .foregroundStyle(block.kind.color)
                .frame(width: 20, height: 20)
                .background(Theme.background, in: .circle)
                .overlay { Circle().strokeBorder(block.kind.color.opacity(0.7)) }
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(label)
    }
}

/// La barra de ⌘F. Solo dibuja: la búsqueda la hace `ComparisonView`.
private struct FindBar: View {
    @Binding var query: String
    let count: Int
    let current: Int?
    let move: (Int) -> Void
    let close: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            TextField("Buscar en las dos versiones", text: $query).accessibilityLabel("Buscar en las dos versiones")
                .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                .focused($isFocused)
                .onSubmit { move(1); isFocused = true }
            if !query.isEmpty {
                Text(count == 0 ? tr("Sin resultados") : tr("\((current ?? -1) + 1) de \(count)")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button("Resultado anterior", systemImage: "chevron.up") { move(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(count == 0)
            Button("Resultado siguiente", systemImage: "chevron.down") { move(1) }.keyboardShortcut("g").disabled(count == 0)
            Spacer()
            Button("Cerrar búsqueda", systemImage: "xmark", action: close)
        }
        .labelStyle(.iconOnly).controlSize(.small)
        .padding(.horizontal, 12).frame(height: 34).background(Theme.raised)
        .task {
            // The panes below change their size when this appears, and a focus given before that is lost.
            try? await Task.sleep(for: .milliseconds(80))
            isFocused = true
        }
    }
}

/// The file that comes out of what has been chosen, before saving it.
private struct MergeResult: View {
    let store: RepositoryStore
    let comparison: Comparison
    let fileName: String
    let states: (left: [DiffLine.ID: SyntaxHighlighter.State], right: [DiffLine.ID: SyntaxHighlighter.State])
    let sides: (left: String, right: String)
    let isConflict: Bool
    let isUTF8: Bool
    let current: Int?
    @Binding var choices: [Int: MergeChoice]
    @Binding var edited: String?
    let output: () -> Data?
    let save: () async -> Void

    /// La misma elección para todos los bloques.
    private func chooseAll(_ choice: MergeChoice) { choices = Dictionary(uniqueKeysWithValues: comparison.blocks.map { ($0.id, choice) }) }

    private var takeAll: some View {
        Group {
            Button("Todo de la izquierda") { chooseAll(.onlyLeft) }
            Button("Todo de la derecha") { chooseAll(MergeChoice()) }
        }
    }

    var body: some View {
        let lines = comparison.result(choices), highlighter = SyntaxHighlighter(fileName: fileName)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Resultado", systemImage: "arrow.triangle.merge").font(.caption.bold())
                let pending = isConflict ? comparison.blocks.count - choices.count : 0
                if edited != nil {
                    Text("Escribiendo a mano").font(.caption).foregroundStyle(Theme.accent)
                } else if isConflict {
                    Text(pending == 0 ? tr("Todo resuelto") : tr("Pendientes: \(pending) de \(comparison.blocks.count)"))
                        .font(.caption).foregroundStyle(pending == 0 ? Theme.added : Theme.warning).fixedSize()
                } else {
                    Text("\(lines.count) líneas").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if edited == nil {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { takeAll }.fixedSize()
                        Menu("Coger todo") { takeAll }.fixedSize()
                    }
                    Button("Escribir en el resultado") { edited = output().flatMap { String(data: $0, encoding: .utf8) } }
                        .disabled(pending > 0 || !isUTF8).fixedSize()
                        .help(isUTF8 ? "Cambiar el resultado a mano antes de guardarlo" : "El archivo no está en UTF-8, y al escribir en él se estropearían las tildes")
                } else {
                    Button("Descartar lo escrito") { edited = nil }
                }
                Button(isConflict ? "Guardar y preparar" : "Guardar resultado") { Task { await save() } }
                    .mainButton().keyboardShortcut("s").disabled(store.isBusy || (pending > 0 && edited == nil)).help("Guardar en tu archivo (⌘S)").fixedSize()
            }
            .lineLimit(1).controlSize(.small).padding(.horizontal, 12).frame(height: 34).background(Theme.raised)
            if let text = edited {
                TextEditor(text: Binding(get: { text }, set: { edited = $0 }))
                    .font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden).padding(.horizontal, 8)
                    .accessibilityLabel("Resultado")
            } else {
                ScrollViewReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in row(index + 1, line, highlighter) }
                        }
                    }
                    .defaultScrollAnchor(.topLeading)
                    .onChange(of: current) { show(current, lines, proxy) }
                    .onChange(of: choices) { show(current, lines, proxy) }
                    .onAppear { show(current, lines, proxy) }
                }
            }
        }
        .background(Theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("resultado")
    }

    /// Mantiene a la vista, en el resultado, el bloque que se mira arriba.
    private func show(_ block: Int?, _ lines: [Comparison.ResultLine], _ proxy: ScrollViewProxy) {
        guard let block, let line = lines.first(where: { $0.block == block }) else { return }
        proxy.scrollTo(line.id, anchor: UnitPoint(x: 0, y: 0.4))
    }

    /// Una línea del resultado. ◀ y ▶ dicen de qué lado viene. Los números negativos son los avisos de conflicto pendiente.
    private func row(_ number: Int, _ line: Comparison.ResultLine, _ highlighter: SyntaxHighlighter?) -> some View {
        let color = line.block.map { comparison.blocks[$0].kind.color }
        return HStack(spacing: 0) {
            (color ?? .clear).frame(width: 4)
            Text(verbatim: "\(number)").foregroundStyle(.tertiary).frame(width: 42, alignment: .trailing)
            Text(line.block == nil || line.id < 0 ? "" : line.isLeft ? "◀" : "▶").font(.system(size: 8)).foregroundStyle(color ?? .clear).frame(width: 20)
                .help(line.isLeft ? sides.left : sides.right)
            Text(CodeText(text: line.text, highlighter: line.id < 0 ? nil : highlighter, state: (line.isLeft ? states.left : states.right)[line.id] ?? .code).styled).lineLimit(1).fixedSize()
        }
        .font(.system(size: 12, design: .monospaced))
        .frame(height: ComparisonLayout.lineHeight)
        .frame(minWidth: 2000, alignment: .leading)
        .background(color?.opacity(line.block == current ? 0.27 : 0.13) ?? .clear)
    }
}

/// The file before both branches changed it, at the part of the current conflict.
private struct OriginalPane: View {
    let base: ConflictBase?
    let current: Int?
    let highlighter: SyntaxHighlighter?
    @State private var states = Memo<[String], [Int: SyntaxHighlighter.State]>()

    private var range: Range<Int>? { current.flatMap { index in base.flatMap { $0.ranges.indices.contains(index) ? $0.ranges[index] : nil } } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Original", systemImage: "clock.arrow.circlepath").font(.caption.bold())
                if let range { Text(range.isEmpty ? tr("Aquí no había nada") : range.count == 1 ? tr("Línea \(range.upperBound)") : tr("Líneas \(range.lowerBound + 1)–\(range.upperBound)")).font(.caption).foregroundStyle(.secondary) }
                Spacer()
            }
            .lineLimit(1).padding(.horizontal, 12).frame(height: 34).background(Theme.raised)
            if let base {
                let states = states(base.lines) { highlighter?.states(base.lines.enumerated().map { ($0.offset, $0.element) }) ?? [:] }
                ScrollViewReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(base.lines.enumerated()), id: \.offset) { index, text in row(index, text, states[index] ?? .code) }
                        }
                    }
                    .defaultScrollAnchor(.topLeading)
                    .onChange(of: current) { show(proxy) }
                    .onAppear { show(proxy) }
                }
            } else {
                ContentUnavailableView("No había una versión anterior", systemImage: "doc.badge.plus", description: Text("Las dos ramas crearon este archivo."))
            }
        }
        .background(Theme.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("original")
    }

    private func show(_ proxy: ScrollViewProxy) {
        if let range { proxy.scrollTo(max(range.lowerBound - (range.isEmpty ? 1 : 0), 0), anchor: UnitPoint(x: 0, y: 0.4)) }
    }

    private func row(_ index: Int, _ text: String, _ state: SyntaxHighlighter.State) -> some View {
        let isCurrent = range?.contains(index) == true, isInConflict = base?.ranges.contains { $0.contains(index) } == true
        return HStack(spacing: 0) {
            (isInConflict ? Theme.warning : .clear).frame(width: 4)
            Text(verbatim: "\(index + 1)").foregroundStyle(.tertiary).frame(width: 42, alignment: .trailing).padding(.trailing, 12)
            Text(CodeText(text: text, highlighter: highlighter, state: state).styled).lineLimit(1).fixedSize()
        }
        .font(.system(size: 12, design: .monospaced))
        .frame(height: ComparisonLayout.lineHeight)
        .frame(minWidth: 2000, alignment: .leading)
        .background(Theme.warning.opacity(isCurrent ? 0.27 : isInConflict ? 0.13 : 0))
        // Where both branches added something.
        .overlay(alignment: .bottom) { if let range, range.isEmpty, index == range.lowerBound - 1 { Theme.warning.frame(height: 2) } }
    }
}

/// Chooses two files, from anywhere, to compare them.
struct CompareFilesSheet: View {
    let store: RepositoryStore
    @State private var left: URL?
    @State private var right: URL?
    @Environment(\.dismiss) private var dismiss

    init(store: RepositoryStore, right: URL?) {
        self.store = store
        _right = State(initialValue: right)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Comparar dos archivos").font(.title2.bold())
            Text("Elígelos o arrástralos desde el Finder. No hace falta que estén en el repositorio.").foregroundStyle(.secondary)
            HStack(spacing: 12) {
                CompareSlot(title: tr("Izquierda"), file: $left, isFolder: false, start: store.client.root)
                Button("Intercambiar", systemImage: "arrow.left.arrow.right") { (left, right) = (right, left) }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Theme.accent).help("Intercambiar")
                CompareSlot(title: tr("Derecha"), file: $right, isFolder: false, start: store.client.root)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Comparar") {
                    guard let left, let right else { return }
                    dismiss()
                    Task { await store.compare(left, with: right) }
                }
                .mainButton().keyboardShortcut(.defaultAction).disabled(left == nil || right == nil || left == right)
            }
        }
        .padding(20).frame(width: 640)
    }
}

/// Offers to put back what the comparator took out of a file; git's own undo does not know about it.
struct RevertedBar: View {
    let store: RepositoryStore

    var body: some View {
        if let change = store.reverted {
            HStack(spacing: 10) {
                Image(systemName: "arrow.uturn.backward.circle.fill").foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text("Has cambiado \((change.path as NSString).lastPathComponent)").lineLimit(1)
                Button("Deshacer el cambio") { Task { await store.undoRevert() } }.disabled(store.isBusy)
                Button("Descartar aviso", systemImage: "xmark") { store.reverted = nil }.labelStyle(.iconOnly).buttonStyle(.plain)
            }
            .controlSize(.small)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.raised, in: .capsule)
            .overlay { Capsule().strokeBorder(Theme.border) }
            .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
            .padding(16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

extension Comparison.Kind {
    var color: Color {
        switch self {
        case .added: Theme.added
        case .removed: Theme.removed
        case .changed: Theme.blue
        case .moved: Theme.violet
        case .conflict: Theme.warning
        }
    }

    var symbol: String {
        switch self {
        case .added: "plus"
        case .removed: "minus"
        case .changed: "pencil"
        case .moved: "arrow.up.arrow.down"
        case .conflict: "exclamationmark"
        }
    }

    /// Next to the line number, for those who do not tell the colours apart.
    var marker: String {
        switch self {
        case .added: "+"
        case .removed: "−"
        case .changed: "~"
        case .moved: "↕"
        case .conflict: "!"
        }
    }

    func title(_ count: Int) -> String {
        switch self {
        case .added: count == 1 ? tr("añadido") : tr("añadidos")
        case .removed: count == 1 ? tr("eliminado") : tr("eliminados")
        case .changed: count == 1 ? tr("modificado") : tr("modificados")
        case .moved: count == 1 ? tr("movido") : tr("movidos")
        case .conflict: count == 1 ? tr("conflicto") : tr("conflictos")
        }
    }
}

private extension Comparison.Line {
    /// De qué color va la línea. En un bloque movido, lo que no se movió (líneas en blanco) cuenta como quitado o añadido.
    func kind(in blocks: [Comparison.Block], isLeft: Bool) -> Comparison.Kind? {
        guard let block else { return nil }
        return movedTo == nil ? (blocks[block].kind == .moved ? (isLeft ? .removed : .added) : blocks[block].kind) : .moved
    }
}

/// Colours, numbers and marks: what stays in place when scrolling sideways.
private struct RowBackgrounds: View, @MainActor Equatable {
    let lines: [Comparison.Line]
    let first: Int
    let blocks: [Comparison.Block]
    let isLeft: Bool
    let current: Range<Int>?
    /// The line found by the search.
    let found: Int?
    let commented: Set<Int>

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                let kind = line.kind(in: blocks, isLeft: isLeft), number = first + index
                let isCurrent = current?.contains(number) == true
                HStack(spacing: 0) {
                    (kind?.color ?? .clear).frame(width: isCurrent ? 5 : 3).frame(width: 5, alignment: .leading)
                    Text(verbatim: "\(number + 1)").foregroundStyle(kind == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(kind!.color))
                        .lineLimit(1).frame(width: 41, alignment: .trailing)
                    Text(kind?.marker ?? "").bold().foregroundStyle(kind?.color ?? .clear).frame(width: 20)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11, design: .monospaced))
                .frame(height: ComparisonLayout.lineHeight)
                .overlay(alignment: .leading) {
                    if commented.contains(number) { Image(systemName: "text.bubble.fill").font(.system(size: 9)).foregroundStyle(Theme.accent).padding(.leading, 7) }
                }
                .background(kind.map { $0.color.opacity(isCurrent ? 0.27 : 0.15) } ?? .clear)
                .overlay { if number == found { Rectangle().strokeBorder(Theme.warning, lineWidth: 1.5) } }
            }
        }
        .accessibilityHidden(true)
    }
}

/// El texto de las filas, con la sintaxis y las palabras cambiadas en color. Es lo más caro de dibujar: con `==`,
/// SwiftUI solo lo rehace si cambia algo de lo que se ve, y no en cada movimiento del scroll.
private struct RowTexts: View, @MainActor Equatable {
    let lines: [Comparison.Line]
    let first: Int
    let blocks: [Comparison.Block]
    let isLeft: Bool
    let highlighter: SyntaxHighlighter?
    let states: [DiffLine.ID: SyntaxHighlighter.State]
    /// Blocks that the joined file leaves out.
    let dimmed: Set<Int>
    let query: String

    static func == (a: Self, b: Self) -> Bool {
        a.first == b.first && a.isLeft == b.isLeft && a.dimmed == b.dimmed && a.query == b.query && a.lines == b.lines && a.blocks == b.blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                let kind = line.kind(in: blocks, isLeft: isLeft)
                Text(CodeText(text: line.text, highlighter: highlighter, state: states[line.id] ?? .code, changes: line.changes, changeColor: isLeft ? Theme.removed : Theme.added, changeStrength: 0.6, query: query).styled)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1).fixedSize()
                    .frame(height: ComparisonLayout.lineHeight)
                    .opacity(line.block.map(dimmed.contains) == true ? 0.4 : 1)
                    .accessibilityLabel(label(first + index + 1, kind) + ": " + line.text)
            }
        }
    }

    private func label(_ number: Int, _ kind: Comparison.Kind?) -> String {
        switch kind {
        case nil: tr("Línea \(number)")
        case .added: tr("Línea \(number), añadida")
        case .removed: tr("Línea \(number), eliminada")
        case .changed: tr("Línea \(number), modificada")
        case .moved: tr("Línea \(number), movida")
        case .conflict: tr("Línea \(number), en conflicto")
        }
    }
}

/// The curves between both versions.
private struct Connectors: View {
    let comparison: Comparison
    let current: Int?
    let left: Double
    let right: Double

    var body: some View {
        Canvas { context, size in
            // Una banda une las líneas `old` de la izquierda con las `new` de la derecha. `a` y `b` son su borde de arriba
            // y de abajo en la izquierda; `c` y `d`, en la derecha. Si un lado no tiene líneas, ahí acaba en punta.
            func band(_ old: Range<Int>, _ new: Range<Int>, _ color: Color, fill: Double, line: Double) {
                let height = ComparisonLayout.lineHeight
                let a = left + Double(old.lowerBound) * height, b = left + Double(old.upperBound) * height
                let c = right + Double(new.lowerBound) * height, d = right + Double(new.upperBound) * height
                guard max(b, d) >= -2, min(a, c) <= size.height + 2 else { return }
                let half = size.width / 2
                func curve(_ path: inout Path, _ from: Double, _ to: Double) {
                    path.addCurve(to: CGPoint(x: size.width, y: to), control1: CGPoint(x: half, y: from), control2: CGPoint(x: half, y: to))
                }
                var shape = Path()
                shape.move(to: CGPoint(x: 0, y: a))
                curve(&shape, a, c)
                shape.addLine(to: CGPoint(x: size.width, y: d))
                shape.addCurve(to: CGPoint(x: 0, y: b), control1: CGPoint(x: half, y: d), control2: CGPoint(x: half, y: b))
                shape.closeSubpath()
                context.fill(shape, with: .color(color.opacity(fill)))
                var edges = Path()
                edges.move(to: CGPoint(x: 0, y: a))
                curve(&edges, a, c)
                edges.move(to: CGPoint(x: 0, y: b))
                curve(&edges, b, d)
                context.stroke(edges, with: .color(color.opacity(0.9)), lineWidth: line)
            }
            for block in comparison.blocks where block.kind != .moved {
                band(block.left, block.right, block.kind.color, fill: block.id == current ? 0.34 : 0.18, line: block.id == current ? 2 : 1)
            }
            // Lo movido se une aparte, porque sus dos mitades están en bloques distintos.
            for move in comparison.moves {
                let isCurrent = comparison.left[move.left.lowerBound].block == current || comparison.right[move.right.lowerBound].block == current
                band(move.left, move.right, Comparison.Kind.moved.color, fill: isCurrent ? 0.34 : 0.14, line: isCurrent ? 2 : 1)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The whole file at a glance; a click goes there.
private struct ComparisonMap: View {
    let comparison: Comparison
    let layout: ComparisonLayout
    let top: Double
    let visible: Double
    let current: Int?
    let go: (Double) -> Void

    var body: some View {
        Canvas { context, size in
            // A short file is drawn at its own size instead of stretched.
            let scale = scale(size.height)
            for block in comparison.blocks {
                let rect = CGRect(x: 4, y: layout.starts[block.id] * scale, width: size.width - 6, height: max(layout.lengths[block.id] * scale, 3))
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(block.kind.color.opacity(block.id == current ? 1 : 0.7)))
            }
            let window = CGRect(x: 1.5, y: max(top, 0) * scale, width: size.width - 2.5, height: max(min(visible, layout.height) * scale, 12))
            context.fill(Path(roundedRect: window, cornerRadius: 3), with: .color(Theme.ink.opacity(0.1)))
            context.stroke(Path(roundedRect: window, cornerRadius: 3), with: .color(Theme.ink.opacity(0.3)))
        }
        .background(Theme.panel)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { go($0.location.y / scale(visible)) })
        .help("Mapa de los cambios")
        .accessibilityHidden(true)
    }

    private func scale(_ height: Double) -> Double { min(height / max(layout.height, 1), 1) }
}
