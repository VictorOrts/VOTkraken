import Foundation

/// Named after GitHub's API; GitLab and Bitbucket translate theirs.
struct PullRequest: Identifiable, Hashable, Decodable, Sendable {
    struct User: Hashable, Decodable, Sendable {
        let login: String
        var id: Int? = nil
    }
    struct Ref: Hashable, Decodable, Sendable {
        let ref: String
        let sha: String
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
    let head: Ref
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
        sourceAddress == nil && (head.label.map { $0.hasPrefix(repository.owner + ":") } ?? true)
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
    let mergeableState: String?
    let merged: Bool?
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
}

extension [CheckRun] {
    /// The result of them all, or `nil` when there are none.
    var summary: CheckRun.State? {
        isEmpty ? nil : contains { $0.state == .failed } ? .failed : contains { $0.state == .running } ? .running : .passed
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
