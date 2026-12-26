import SwiftUI

/// Moves through a tour, under the map.
struct TourBar: View {
    let tour: CodemapTour
    @Binding var position: Int
    let exists: (String) -> Bool
    let close: () -> Void

    var body: some View {
        let step = tour.steps[min(position, tour.steps.count - 1)]
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(tour.name) · \(position + 1) de \(tour.steps.count)").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: (step.path as NSString).lastPathComponent).font(.headline)
                if !exists(step.path) { Text("Este archivo ya no existe.").foregroundStyle(Theme.warning) }
                if !step.text.isEmpty { Text(verbatim: step.text).textSelection(.enabled) }
            }
            Spacer()
            Button("Anterior", systemImage: "chevron.left") { position -= 1 }.disabled(position == 0)
                .labelStyle(.iconOnly).help("Paso anterior")
            Button("Siguiente", systemImage: "chevron.right") { position += 1 }.disabled(position >= tour.steps.count - 1)
                .labelStyle(.iconOnly).help("Paso siguiente")
            Button("Salir", action: close)
        }
        .padding(14)
        .background(Theme.raised)
        .overlay(alignment: .top) { Theme.border.frame(height: 1) }
    }
}

struct TourEditor: View {
    let paths: [String]
    let save: (CodemapTour) -> Void
    @State private var tour: CodemapTour
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    init(tour: CodemapTour, paths: [String], save: @escaping (CodemapTour) -> Void) {
        self.paths = paths
        self.save = save
        _tour = State(initialValue: tour)
    }

    private var matches: [String] {
        search.isEmpty ? [] : Array(paths.lazy.filter { $0.localizedStandardContains(search) }.prefix(6))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recorrido").font(.title2.bold())
            TextField("Nombre", text: $tour.name).accessibilityLabel("Nombre").textFieldStyle(.roundedBorder)
            List {
                ForEach(tour.steps) { step in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(verbatim: step.path).font(.callout.bold()).lineLimit(1).truncationMode(.head)
                            Spacer()
                            Button("Quitar", systemImage: "trash") { tour.steps.removeAll { $0.id == step.id } }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                        TextField("Explicación", text: $tour.steps.row(step).text, axis: .vertical).accessibilityLabel("Explicación").lineLimit(1...5).textFieldStyle(.roundedBorder)
                    }
                    .padding(.vertical, 4)
                }
                .onMove { tour.steps.move(fromOffsets: $0, toOffset: $1) }
            }
            .overlay { if tour.steps.isEmpty { Text("Añade archivos con el buscador.").foregroundStyle(.secondary) } }
            TextField("Buscar un archivo para añadirlo", text: $search).accessibilityLabel("Buscar un archivo para añadirlo").textFieldStyle(.roundedBorder)
            ForEach(matches, id: \.self) { path in
                Button { tour.steps.append(.init(path: path)); search = "" } label: {
                    Label { Text(verbatim: path) } icon: { Image(systemName: "plus") }.lineLimit(1)
                }
                .buttonStyle(.link)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") { save(tour); dismiss() }
                    .mainButton()
                    .disabled(tour.name.isEmpty || tour.steps.isEmpty)
            }
        }
        .padding(20).frame(width: 560, height: 560).sheetStyle()
    }
}
