import Foundation

/// Running jobs arranged by the session they belong to, with a subagent's own jobs nested under it.
nonisolated struct ActivityJobTree: Equatable, Sendable {
    struct Node: Equatable, Identifiable, Sendable {
        let job: OCV2Job
        let children: [Node]
        var id: String { job.id }

        /// Every job in this subtree, once.
        var allJobs: [OCV2Job] { [job] + children.flatMap(\.allJobs) }
    }

    struct Group: Equatable, Identifiable, Sendable {
        /// The main session at the top of the chain (the session itself when no parent is known).
        let rootSessionID: String
        let nodes: [Node]
        var id: String { rootSessionID }
        var jobCount: Int { nodes.reduce(0) { $0 + $1.allJobs.count } }
    }

    let groups: [Group]

    /// Distinct running jobs. A job nested under a subagent is counted once, not again under its session.
    var jobCount: Int { groups.reduce(0) { $0 + $1.jobCount } }

    /// A missing parent, a loop in the session links, or a subagent pointing at itself never hides a job:
    /// the job falls back to a top-level position under its own session.
    static func build(jobs: [OCV2Job], parents: [String: String]) -> ActivityJobTree {
        var unique: [OCV2Job] = []
        var seenIDs: Set<String> = []
        for job in jobs where seenIDs.insert(job.id).inserted { unique.append(job) }

        // A job that runs inside a subagent's child session hangs under that subagent job.
        var jobsByChildSession: [String: OCV2Job] = [:]
        for job in unique {
            if let child = job.childSessionID?.nilIfBlank, child != job.sessionID, jobsByChildSession[child] == nil {
                jobsByChildSession[child] = job
            }
        }

        func parentJob(of job: OCV2Job) -> OCV2Job? {
            guard let parent = jobsByChildSession[job.sessionID], parent.id != job.id else { return nil }
            return parent
        }

        // Break loops: a job whose ancestor chain returns to itself becomes a top-level node.
        func isInLoop(_ job: OCV2Job) -> Bool {
            var seen: Set<String> = [job.id]
            var current = job
            while let parent = parentJob(of: current) {
                if !seen.insert(parent.id).inserted { return true }
                current = parent
            }
            return false
        }

        var childrenByParent: [String: [OCV2Job]] = [:]
        var topLevel: [OCV2Job] = []
        for job in unique {
            if let parent = parentJob(of: job), !isInLoop(job) {
                childrenByParent[parent.id, default: []].append(job)
            } else {
                topLevel.append(job)
            }
        }

        func node(for job: OCV2Job, visited: Set<String>) -> Node {
            let next = visited.union([job.id])
            let kids = (childrenByParent[job.id] ?? [])
                .filter { !next.contains($0.id) }
                .map { node(for: $0, visited: next) }
            return Node(job: job, children: kids)
        }

        var order: [String] = []
        var nodesByRoot: [String: [Node]] = [:]
        for job in topLevel {
            let root = BackgroundJobsService.chain(from: job.sessionID, parents: parents).last ?? job.sessionID
            if nodesByRoot[root] == nil { order.append(root) }
            nodesByRoot[root, default: []].append(node(for: job, visited: []))
        }
        let groups = order.map { root in
            Group(rootSessionID: root, nodes: (nodesByRoot[root] ?? []).sorted { $0.job.startedAt < $1.job.startedAt })
        }
        return ActivityJobTree(groups: groups)
    }
}
