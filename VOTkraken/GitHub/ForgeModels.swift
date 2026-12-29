import Foundation

/// Named after GitHub's API; GitLab and Bitbucket translate theirs.
struct PullRequest: Identifiable, Hashable, Decodable, Sendable {
    struct User: Hashable, Decodable, Sendable {
        let login: String
        var id: Int? = nil
    }
    struct Ref: Hashable, Decodable, Sendable {
        let ref: String
        var sha: String
        /// "owner:branch".
        var label: String? = nil
    }
    struct Label: Hashable, Decodable, Sendable { let name: String }

    let number: Int
    let title: String
    let body: String?
    let draft: Bool?
    let htmlUrl: URL
    let updatedAt: Date
    let user: User?
    var head: Ref
    let base: Ref
    let labels: [Label]
    var state: String? = nil
    var assignees: [User]? = nil
    var requestedReviewers: [User]? = nil
    /// Where to download the branch from, when the service has no special ref for it.
    var sourceAddress: String? = nil

    var id: Int { number }
    var isOpen: Bool { state == nil || state == "open" }

    /// Whether its branch lives in this repository and not in a fork.
    func isFrom(_ repository: ForgeRepository) -> Bool {
        sourceAddress == nil && (head.label.map { $0.lowercased().hasPrefix(repository.owner.lowercased() + ":") } ?? true)
    }

    /// Whether its branch lives in this fork. GitLab only says that it comes from some fork, and that is not enough.
    func isFrom(fork: ForgeRepository) -> Bool {
        switch fork.kind {
        case .gitHub: head.label?.lowercased() == "\(fork.owner):\(head.ref)".lowercased()
        case .gitLab: false
        case .bitbucket: sourceAddress.flatMap { ForgeRepository(address: $0) }?.isSame(as: fork) == true
        }
    }
}

/// A comment already published, on a line or on the conversation.
struct PublishedComment: Identifiable, Hashable, Decodable, Sendable {
    let id: Int
    let body: String?
    let user: PullRequest.User?
    let createdAt: Date
    /// Only for comments on lines. `line` is missing once the code has changed.
    let path: String?
    let line: Int?
    let side: String?
    let inReplyToId: Int?
    var startLine: Int? = nil
    /// Only on the first comment of a thread that can be resolved.
    var threadID: String? = nil
    var isResolved: Bool? = nil
}

struct PublishedReview: Identifiable, Hashable, Decodable, Sendable {
    let id: Int
    let body: String?
    let user: PullRequest.User?
    let state: String
    let submittedAt: Date?
}

/// Everything already said about a pull request.
struct Conversation: Equatable, Sendable {
    var comments: [PublishedComment] = []
    var lineComments: [PublishedComment] = []
    var reviews: [PublishedReview] = []
}

struct MergeState: Hashable, Decodable, Sendable {
    /// GitHub computes this in the background; `nil` means "not yet".
    let mergeable: Bool?
    /// GitHub's names, or GitLab's own when GitHub has none for that reason.
    let mergeableState: String?
    let merged: Bool?
    var state: String? = nil
    /// Where the branch is now, which may be past what is being reviewed.
    var head: PullRequest.Ref? = nil

    enum Tone: Sendable { case good, warning, bad, neutral }

    var isClosed: Bool { merged != true && state != nil && state != "open" }

    var canMerge: Bool {
        mergeable == true && merged != true && !isClosed
            && ["clean", "unstable", "has_hooks", "behind", "unknown", "unchecked"].contains(mergeableState ?? "unknown")
    }

    func summary(_ service: String) -> (text: String, tone: Tone) {
        if merged == true { return (tr("Ya está fusionada"), .good) }
        if isClosed { return (tr("Está cerrada sin fusionar"), .neutral) }
        return switch (mergeable, mergeableState) {
        case (_, "empty"): (tr("No hay cambios que fusionar"), .neutral)
        case (_, "commits_status"): (tr("La rama de origen no existe o no tiene commits"), .warning)
        case (nil, _): (tr("\(service) todavía lo está calculando"), .neutral)
        case (false, _): (tr("Hay conflictos con la rama base"), .bad)
        case (_, "blocked"): (tr("Faltan aprobaciones o checks obligatorios"), .warning)
        case (_, "not_approved"): (tr("Faltan aprobaciones"), .warning)
        case (_, "requested_changes"): (tr("Hay cambios pedidos en una revisión"), .warning)
        case (_, "discussions_not_resolved"): (tr("Quedan conversaciones sin resolver"), .warning)
        case (_, "ci_must_pass"), (_, "status_checks_must_pass"): (tr("Faltan checks obligatorios"), .warning)
        case (_, "ci_still_running"): (tr("Los checks obligatorios siguen en curso"), .warning)
        case (_, "need_rebase"): (tr("Antes de fusionar hay que hacer rebase sobre la base"), .warning)
        case (_, "merge_request_blocked"): (tr("Depende de otra que aún no está fusionada"), .warning)
        case (_, "behind"): (tr("La rama va por detrás de la base"), .warning)
        case (_, "draft"): (tr("Es un borrador"), .warning)
        case (_, "unstable"): (tr("Se puede fusionar, pero fallan checks"), .warning)
        case (_, "unchecked"): (tr("Abierta. \(service) no avisa de los conflictos hasta que se fusiona"), .neutral)
        default: canMerge ? (tr("Lista para fusionar"), .good) : (tr("\(service) no permite fusionarla todavía: \(mergeableState ?? "")"), .warning)
        }
    }
}

enum MergeMethod: String, CaseIterable, Sendable {
    case merge, squash, rebase
    var title: String {
        switch self {
        case .merge: "Merge commit"
        case .squash: "Squash"
        case .rebase: "Rebase"
        }
    }
}

struct Issue: Identifiable, Hashable, Decodable, Sendable {
    struct PullRequestLink: Hashable, Decodable, Sendable {}
    let number: Int
    let title: String
    let body: String?
    let htmlUrl: URL
    let updatedAt: Date
    let user: PullRequest.User?
    let labels: [PullRequest.Label]
    let assignees: [PullRequest.User]?
    let comments: Int
    /// GitHub lists pull requests as issues too; this tells them apart.
    var pullRequest: PullRequestLink? = nil
    var state: String? = nil
    var id: Int { number }
    var isOpen: Bool { state == nil || state == "open" }

    /// "issue-42-corrige-el-login"
    var branchName: String {
        let plain = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en"))
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.prefix(6)
        return (["issue-\(number)"] + words.map(String.init)).joined(separator: "-")
    }
}

struct CheckRun: Hashable, Sendable {
    enum State: Sendable { case passed, failed, running }
    let name: String
    let state: State
    var url: URL?
    /// Set when the log can be downloaded.
    var logID: Int?
    /// Set when it can be asked for its steps, or run again.
    var jobID: Int?
    /// It has not started yet.
    var isQueued = false
    var started: Date?
    var finished: Date?
    var steps: [CheckStep] = []

    /// The one running now, or the one that failed.
    var currentStep: CheckStep? { steps.first { $0.state == .failed } ?? steps.first { $0.state == .running } }
}

struct CheckStep: Hashable, Sendable {
    let name: String
    /// `nil` when its turn has not come.
    let state: CheckRun.State?
}

extension [CheckRun] {
    /// The result of them all, or `nil` when there are none.
    var summary: CheckRun.State? {
        isEmpty ? nil : contains { $0.state == .failed } ? .failed : contains { $0.state == .running } ? .running : .passed
    }

    var finishedCount: Int { count { $0.state != .running } }
    var isRunning: Bool { finishedCount < count }

    /// What needs attention first.
    var byUrgency: [CheckRun] {
        func rank(_ run: CheckRun) -> Int { run.state == .failed ? 0 : run.state == .passed ? 3 : run.isQueued ? 2 : 1 }
        return enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
}

struct ReviewComment: Identifiable, Hashable, Codable, Sendable {
    /// GitHub's names: LEFT is the old version of the file, RIGHT the new one.
    enum Side: String, Codable, Sendable { case LEFT, RIGHT }
    var id = UUID()
    let path: String
    let line: Int
    let side: Side
    var body: String
    /// The number on the other side, for lines that did not change.
    var otherLine: Int?
    /// Its name in the old version, when the file was renamed.
    var oldPath: String?
}

enum ReviewVerdict: String, CaseIterable, Sendable {
    case comment = "COMMENT", approve = "APPROVE", requestChanges = "REQUEST_CHANGES"
    var title: String {
        switch self {
        case .comment: tr("Comentar")
        case .approve: tr("Aprobar")
        case .requestChanges: tr("Pedir cambios")
        }
    }
}
