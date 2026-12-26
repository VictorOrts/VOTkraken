import Foundation

/// A line in one half of a row. Top edges end at the node's height, bottom edges start there.
struct GraphEdge: Hashable, Sendable {
    let from: Int
    let to: Int
    /// Lane that gives the line its colour.
    let lane: Int
    var isWIP = false
}

struct GraphRow: Identifiable, Equatable, Sendable {
    let commit: Commit
    let lane: Int
    let top: [GraphEdge]
    let bottom: [GraphEdge]
    var id: String { commit.hash }
}

struct GraphLayout: Equatable, Sendable {
    private(set) var rows: [GraphRow] = []
    private(set) var laneCount = 1

    /// Expects commits ordered so that children always precede their parents.
    init(_ commits: [Commit] = []) {
        // Each lane holds the hash of the commit it is waiting for.
        var lanes: [String?] = []
        var wipLane: Int?
        rows.reserveCapacity(commits.count)

        func freeLane() -> Int {
            if let index = lanes.firstIndex(where: { $0 == nil }) { return index }
            lanes.append(nil)
            return lanes.count - 1
        }

        for commit in commits {
            let incoming = lanes
            let lane = lanes.firstIndex(of: commit.hash) ?? freeLane()
            let top = incoming.enumerated().compactMap { index, hash -> GraphEdge? in
                guard let hash else { return nil }
                return GraphEdge(from: index, to: hash == commit.hash ? lane : index, lane: index,
                                 isWIP: index == wipLane)
            }
            for index in lanes.indices where lanes[index] == commit.hash { lanes[index] = nil }
            if let current = wipLane, lanes[current] == nil { wipLane = nil }

            var bottom = lanes.enumerated().compactMap { index, hash in
                hash.map { _ in GraphEdge(from: index, to: index, lane: index, isWIP: index == wipLane) }
            }
            for (position, parent) in commit.parents.enumerated() {
                let target: Int
                if position == 0 {
                    target = lane // The first parent continues the line, even if another lane waits for it.
                } else {
                    target = lanes.firstIndex(of: parent) ?? freeLane()
                }
                lanes[target] = parent
                if commit.isWIP { wipLane = target }
                bottom.append(GraphEdge(from: lane, to: target, lane: target, isWIP: commit.isWIP))
            }

            laneCount = max(laneCount, lanes.count)
            rows.append(GraphRow(commit: commit, lane: lane, top: top, bottom: bottom))
            while let last = lanes.last, last == nil { lanes.removeLast() }
        }
    }
}
