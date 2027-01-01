import SwiftUI

struct ImageDiffView: View {
    let store: RepositoryStore
    let selection: FileSelection

    private enum Mode: String, CaseIterable { case sideBySide = "Lado a lado", swipe = "Deslizar", fade = "Fundido" }

    @State private var versions: FileVersions?
    /// Read once, and not each time the slider moves.
    @State private var images: (old: NSImage?, new: NSImage?)
    @State private var mode = Mode.sideBySide
    @State private var amount = 0.5

    static func supports(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "tiff", "bmp", "ico", "icns", "heic", "svg", "pdf"]
            .contains((path as NSString).pathExtension.lowercased())
    }

    var body: some View {
        VStack(spacing: 12) {
            if let versions {
                let (old, new) = images
                if let old, let new {
                    Picker("Comparación", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    if mode == .sideBySide {
                        HStack(spacing: 16) {
                            labeled(tr("Antes"), old, versions.old, Theme.removed)
                            labeled(tr("Después"), new, versions.new, Theme.added)
                        }
                    } else {
                        overlay(old, new)
                        Slider(value: $amount) { Text("Antes / después") }.labelsHidden().frame(maxWidth: 360)
                    }
                } else if let image = new ?? old {
                    labeled(new == nil ? tr("Eliminada") : tr("Añadida"), image, versions.new ?? versions.old,
                            new == nil ? Theme.removed : Theme.added)
                } else {
                    ContentUnavailableView("No se puede mostrar la imagen", systemImage: "photo")
                }
            } else {
                ProgressView()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The diff changes when the file does, so it also refreshes the preview.
        .task(id: store.diff) {
            let found = await store.client.versions(of: selection)
            images = (found.old.flatMap(NSImage.init(data:)), found.new.flatMap(NSImage.init(data:)))
            versions = found
        }
    }

    private func labeled(_ title: String, _ image: NSImage, _ data: Data?, _ color: Color) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline).foregroundStyle(color)
            picture(image).border(color.opacity(0.5))
            Text(details(image, data)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func details(_ image: NSImage, _ data: Data?) -> String {
        let pixels = image.representations.first.map { ($0.pixelsWide, $0.pixelsHigh) }
        let size = (data?.count ?? 0).formatted(.byteCount(style: .file))
        guard let (width, height) = pixels, width > 0 else { return size }
        return "\(width) × \(height) · \(size)"
    }

    private func picture(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().scaledToFit()
            .frame(maxWidth: max(image.size.width, 64), maxHeight: max(image.size.height, 64))
            .background(Theme.raised)
    }

    private func overlay(_ old: NSImage, _ new: NSImage) -> some View {
        picture(old)
            .overlay {
                Image(nsImage: new).resizable().scaledToFit()
                    .background(mode == .swipe ? Theme.raised : .clear)
                    .opacity(mode == .fade ? amount : 1)
                    .mask(alignment: .leading) {
                        GeometryReader { Rectangle().frame(width: mode == .swipe ? $0.size.width * amount : $0.size.width) }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
