import Foundation

/// Branch names of the git-flow workflow, stored where the original tool keeps them.
struct GitFlowConfig: Equatable, Sendable {
    var main = "main"
    var develop = "develop"
    var feature = "feature/"
    var release = "release/"
    var hotfix = "hotfix/"

    func prefix(_ kind: GitFlowKind) -> String {
        switch kind {
        case .feature: feature
        case .release: release
        case .hotfix: hotfix
        }
    }

    func start(_ kind: GitFlowKind) -> String { kind == .hotfix ? main : develop }

    /// The kind and short name of a git-flow branch.
    func parse(_ branch: String) -> (kind: GitFlowKind, name: String)? {
        for kind in GitFlowKind.allCases {
            let prefix = prefix(kind)
            if !prefix.isEmpty, let name = branch.dropping(prefix: prefix), !name.isEmpty { return (kind, name) }
        }
        return nil
    }
}

enum GitFlowKind: String, CaseIterable, Sendable {
    case feature = "Feature", release = "Release", hotfix = "Hotfix"
    /// Releases and hotfixes also go to the main branch, with a tag.
    var isPublished: Bool { self != .feature }
}

extension GitClient {
    private static let flowKeys: [(String, WritableKeyPath<GitFlowConfig, String> & Sendable)] = [
        ("gitflow.branch.master", \.main), ("gitflow.branch.develop", \.develop),
        ("gitflow.prefix.feature", \.feature), ("gitflow.prefix.release", \.release), ("gitflow.prefix.hotfix", \.hotfix),
    ]

    /// `nil` until the repository is set up for git-flow.
    func gitFlow() async -> GitFlowConfig? {
        var config = GitFlowConfig()
        for (key, path) in Self.flowKeys {
            let value = try? await GitRunner.run(["config", "--get", key], in: root).trimmedString
            if let value { config[keyPath: path] = value } else if path == \.main || path == \.develop { return nil }
        }
        return config
    }

    func setUpGitFlow(_ config: GitFlowConfig, branches: [String]) async throws {
        guard branches.contains(config.main) else { throw GitError(command: "", message: tr("No existe la rama «\(config.main)».")) }
        if !branches.contains(config.develop) { try await run("branch", config.develop, config.main) }
        for (key, path) in Self.flowKeys { try await run("config", "--local", key, config[keyPath: path]) }
    }

    func startFlow(_ kind: GitFlowKind, name: String, config: GitFlowConfig) async throws {
        try await run("switch", "--no-track", "-c", config.prefix(kind) + name, config.start(kind))
    }

    /// Every step is skipped when it is already done, so it can be repeated after solving a conflict.
    func finishFlow(_ branch: String, config: GitFlowConfig, deletingBranch: Bool) async throws {
        guard let (kind, name) = config.parse(branch) else { return }
        if kind.isPublished {
            try await mergeFlow(branch, into: config.main)
            let hasTag = try await !run("tag", "--list", name).isEmpty
            if !hasTag { try await run("tag", "-a", name, "-m", name, config.main) }
        }
        try await mergeFlow(branch, into: config.develop)
        if deletingBranch { try await run("branch", "-d", "--", branch) }
    }

    private func mergeFlow(_ branch: String, into target: String) async throws {
        let isMerged = try await run("rev-list", "--count", "\(target)..\(branch)").trimmedString == "0"
        try await run("switch", target)
        if !isMerged { try await run("merge", "--no-ff", "--no-edit", branch) }
    }
}
