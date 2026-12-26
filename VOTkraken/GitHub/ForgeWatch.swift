import Foundation
import UserNotifications

/// What we knew about a repository's pull requests the last time we looked.
struct ForgeWatch: Equatable, Sendable {
    struct Event: Equatable, Sendable {
        let title: String
        let body: String
    }

    /// Pull requests waiting for my review.
    var reviews: [Int: String] = [:]
    /// My own pull requests.
    var checks: [Int: CheckRun.State] = [:]
    var titles: [Int: String] = [:]

    init(reviews: [Int: String] = [:], checks: [Int: CheckRun.State] = [:], titles: [Int: String] = [:]) {
        (self.reviews, self.checks, self.titles) = (reviews, checks, titles)
    }

    init(_ forge: any Forge, user: String) async throws {
        let pulls = try await forge.pullRequests(ItemQuery()).items
        for pull in pulls where pull.requestedReviewers?.contains(where: { $0.login == user }) == true {
            reviews[pull.number] = pull.title
        }
        for pull in pulls where pull.user?.login == user {
            titles[pull.number] = pull.title
            checks[pull.number] = try? await forge.checks(for: pull).summary
        }
    }

    /// Only news: what was already so the first time is not worth an alert.
    func events(since old: ForgeWatch, repository: String) -> [Event] {
        let asked = reviews.filter { old.reviews[$0.key] == nil }.sorted { $0.key < $1.key }.map { number, title in
            Event(title: tr("Te piden una revisión en \(repository)"), body: "#\(number) \(title)")
        }
        let finished = checks.filter { $0.value != .running && old.checks[$0.key] == .running }.sorted { $0.key < $1.key }.map { number, state in
            Event(title: state == .passed ? tr("Checks correctos en \(repository)") : tr("Fallan los checks en \(repository)"),
                  body: "#\(number) \(titles[number] ?? "")")
        }
        return asked + finished
    }
}

enum Notifier {
    static let minutesKey = "forgeNotificationsMinutes"

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func send(_ event: ForgeWatch.Event) async {
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound) = (event.title, event.body, .default)
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
