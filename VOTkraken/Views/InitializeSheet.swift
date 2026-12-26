import SwiftUI

struct InitializeSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var new: NewRepository
    let existing: NewRepository.Existing

    private var isMissingSomething: Bool {
        new.branch.allSatisfy(\.isWhitespace) || new.license != nil && new.author.allSatisfy(\.isWhitespace)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Inicializar «\(new.name)»").font(.title2.bold())
            if let parent = existing.parent {
                Label("Esta carpeta ya está dentro del repositorio «\(parent.lastPathComponent)». Quedará un repositorio dentro de otro.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                LabeledContent("Carpeta") {
                    Text(verbatim: (new.folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                }
                TextField("Rama principal", text: $new.branch)
                Toggle(existing.readme ? "README (ya tienes uno)" : "Añadir un README", isOn: $new.addsReadme).disabled(existing.readme)
                if new.addsReadme { TextField("Descripción", text: $new.summary, prompt: Text("Opcional")) }
                Picker(".gitignore", selection: $new.ignores) {
                    Text(existing.ignore ? "Ya tienes uno" : "Ninguno").tag(NewRepository.IgnoreTemplate?.none)
                    ForEach(NewRepository.IgnoreTemplate.allCases, id: \.self) { Text($0.title).tag(NewRepository.IgnoreTemplate?.some($0)) }
                }
                .disabled(existing.ignore)
                Picker("Licencia", selection: $new.license) {
                    Text(existing.license ? "Ya tienes una" : "Ninguna").tag(NewRepository.License?.none)
                    ForEach(NewRepository.License.allCases, id: \.self) { Text(verbatim: $0.rawValue).tag(NewRepository.License?.some($0)) }
                }
                .disabled(existing.license)
                if new.license != nil { TextField("Autor", text: $new.author) }
                Toggle("Hacer el primer commit con estos archivos", isOn: $new.commits).disabled(new.files().isEmpty)
            }
            Text("Tus archivos no se modifican ni se añaden al commit.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Inicializar") {
                    dismiss()
                    Task { await app.create(new) }
                }
                .mainButton().disabled(isMissingSomething)
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}
