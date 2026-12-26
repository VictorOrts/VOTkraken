import Foundation

/// Who commits and when.
struct RepositoryStatistics: Equatable, Sendable {
    struct Count<Key: Hashable & Sendable>: Identifiable, Equatable, Sendable {
        let key: Key
        let count: Int
        var id: Key { key }
    }

    var total = 0
    /// From most to fewest commits.
    var authors: [Count<String>] = []
    /// Consecutive, including the empty ones.
    var weeks: [Count<Date>] = []

    /// At least twelve weeks, so a new repository does not show one huge bar.
    var shownWeeks: ClosedRange<Date> {
        let week: TimeInterval = 7 * 24 * 3600
        let end = (weeks.last?.key ?? .now) + week
        return min(weeks.first?.key ?? end, end - 12 * week)...end
    }
    /// 24 values.
    var hours: [Count<Int>] = []

    /// Parses `git log -z --format=%aN%x1f%at`.
    init(_ data: Data, author: String? = nil, calendar: Calendar = .current) {
        var byAuthor: [String: Int] = [:], byWeek: [Date: Int] = [:], byHour: [Int: Int] = [:]
        for record in data.split(separator: 0) {
            let f = Data(record).fields(separatedBy: 0x1f)
            guard f.count == 2, let time = TimeInterval(f[1]) else { continue }
            byAuthor[f[0], default: 0] += 1
            guard author == nil || author == f[0] else { continue }
            total += 1
            let date = Date(timeIntervalSince1970: time)
            byHour[calendar.component(.hour, from: date), default: 0] += 1
            if let week = calendar.dateInterval(of: .weekOfYear, for: date)?.start { byWeek[week, default: 0] += 1 }
        }
        authors = byAuthor.map { Count(key: $0.key, count: $0.value) }.sorted { ($1.count, $0.key) < ($0.count, $1.key) }
        hours = (0..<24).map { Count(key: $0, count: byHour[$0] ?? 0) }
        guard var week = byWeek.keys.min(), let last = byWeek.keys.max() else { return }
        while week <= last {
            weeks.append(Count(key: week, count: byWeek[week] ?? 0))
            // Through the interval, because a week with a clock change is not seven days of 24 hours.
            guard let next = calendar.dateInterval(of: .weekOfYear, for: week)?.end, next > week else { break }
            week = next
        }
    }
}

extension GitClient {
    /// Commits of the current branch, without merges.
    func commitDates(days: Int?) async throws -> Data {
        guard try await status().headHash != nil else { return Data() }
        return try await GitRunner.run(["log", "-z", "--no-merges", "--format=%aN%x1f%at"]
                                       + (days.map { ["--since=\($0).days"] } ?? []) + ["HEAD", "--"], in: root)
    }
}
