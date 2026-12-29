import Foundation

/// Two folders or two revisions, as a tree that fills the window.
extension RepositoryStore {
    func compareFolders(_ left: URL, with right: URL) async {
        await openFolders { _ in try await FolderComparison.compare(left, right) }
    }

    func compareTrees(_ left: String, with right: String) async {
        let (from, to) = (references.ref(left), references.ref(right))
        await openFolders { try await $0.compareTrees(from, to) }
    }

    private func openFolders(_ read: (GitClient) async throws -> FolderComparison) async {
        isReadingFolders = true
        defer { isReadingFolders = false }
        do {
            let found = try await read(client)
            closeDiff()
            folders = found
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Only folders change under the user; a revision is always the same.
    func reloadFolders() async {
        guard case .folders(let left, let right)? = folders?.source else { return }
        let old = folders
        guard let new = try? await FolderComparison.compare(left, right), folders == old, new != old else { return }
        folders = new
    }

    func closeFolders() {
        closeDiff()
        folders = nil
    }
}
