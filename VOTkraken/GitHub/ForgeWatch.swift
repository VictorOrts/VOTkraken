import Foundation
import UserNotifications

/// What we knew about a repository's pull requests the last time we looked.
struct ForgeWatch: Equatable, Sendable {
    struct Event: Equatable, Sendable {
        let title: String
        let body: String
        /// The pull request it is about.
        let number: Int
    }

    /// Pull requests waiting for my review.
    var reviews: [Int: String] = [:]
    /// My own pull requests.
    var checks: [Int: CheckRun.State] = [:]
    var titles: [Int: String] = [:]
    /// The commit those checks belong to.
    var heads: [Int: String] = [:]
    /// Their checks have never been read, so whatever comes next may be old.
    var unread: Set<Int> = []

    init(reviews: [Int: String] = [:], checks: [Int: CheckRun.State] = [:], titles: [Int: String] = [:], heads: [Int: String] = [:],
         unread: Set<Int> = []) {
        (self.reviews, self.checks, self.titles, self.heads, self.unread) = (reviews, checks, titles, heads, unread)
    }

    init(_ forge: any Forge, user: String, after old: ForgeWatch? = nil) async throws {
        let pulls = try await forge.pullRequests(ItemQuery()).items
        for pull in pulls where pull.requestedReviewers?.contains(where: { $0.login == user }) == true {
            reviews[pull.number] = pull.title
        }
        for pull in pulls where pull.user?.login == user {
            titles[pull.number] = pull.title
            do {
                checks[pull.number] = try await forge.checks(for: pull).summary
                heads[pull.number] = pull.head.sha
            } catch {
                // What was known still holds, so the next look does not announce it again.
                checks[pull.number] = old?.checks[pull.number]
                heads[pull.number] = old?.heads[pull.number]
                if heads[pull.number] == nil { unread.insert(pull.number) }
            }
        }
    }

    /// Only news: what was already so the first time is not worth an alert.
    func events(since old: ForgeWatch, repository: String) -> [Event] {
        let asked = reviews.filter { old.reviews[$0.key] == nil }.sorted { $0.key < $1.key }.map { number, title in
            Event(title: tr("Te piden una revisión en \(repository)"), body: "#\(number) \(title)", number: number)
        }
        // Quick checks may start and finish between two looks: a new commit, or another result, is news too.
        let finished = checks.filter { number, state in
            state != .running && !old.unread.contains(number) && (old.checks[number] != state || old.heads[number] != heads[number])
        }.sorted { $0.key < $1.key }.map { number, state in
            Event(title: state == .passed ? tr("Checks correctos en \(repository)") : tr("Fallan los checks en \(repository)"),
                  body: "#\(number) \(titles[number] ?? "")", number: number)
        }
        return asked + finished
    }
}

enum Notifier {
    static let minutesKey = "forgeNotificationsMinutes"

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Whether macOS hides them; it can change in System Settings at any moment.
    static func isDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    private static let folderKey = "folder", numberKey = "number"

    /// What to open when the alert is clicked.
    static func target(of info: [AnyHashable: Any]) -> (folder: URL, number: Int)? {
        guard let path = info[folderKey] as? String, let number = info[numberKey] as? Int else { return nil }
        return (URL(fileURLWithPath: path), number)
    }

    static func info(folder: URL, number: Int) -> [AnyHashable: Any] { [folderKey: folder.path, numberKey: number] }

    static func send(_ event: ForgeWatch.Event, folder: URL) async {
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound) = (event.title, event.body, .default)
        content.userInfo = info(folder: folder, number: event.number)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
