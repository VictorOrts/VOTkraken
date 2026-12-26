import SwiftUI

@main
struct VOTkrakenApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        Window("VOTkraken", id: "main") {
            RootView()
                .environment(app)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .frame(minWidth: 1000, minHeight: 600)
                .task { await app.openLaunchRepository() }
        }
        .defaultSize(width: 1400, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Abrir repositorio…") { app.chooseRepository() }
                    .keyboardShortcut("o")
                Button("Clonar repositorio…") { app.isCloning = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Cerrar pestaña") { app.closeSelected() }
                    .keyboardShortcut("w")
                    .disabled(app.selected == nil)
            }
            CommandMenu("Repositorio") {
                Group {
                    Button("Actualizar") { run { await $0.refresh() } }.keyboardShortcut("r")
                    Divider()
                    Button("Fetch") { run { await $0.fetch() } }.keyboardShortcut("f", modifiers: [.command, .shift])
                    Button("Pull") { run { await $0.pull(.merge) } }.keyboardShortcut("l", modifiers: [.command, .shift])
                    Button("Push") { run { await $0.push() } }.keyboardShortcut("p", modifiers: [.command, .shift])
                    Divider()
                    Button("Nueva rama…") { app.selected?.prompt = .branch(at: nil) }.keyboardShortcut("b")
                }
                .disabled(app.selected == nil)
            }
        }
    }

    private func run(_ action: @escaping (RepositoryStore) async -> Void) {
        guard let store = app.selected else { return }
        Task { await action(store) }
    }
}
