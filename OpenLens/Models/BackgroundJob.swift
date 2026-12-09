import Foundation

/// A background job from `GET /api/experimental/job` (`Job.Info`): a shell
/// command, subagent, image or video generation, or Code Mode script that
/// keeps running after the visible reply ends.
nonisolated struct OCV2Job: Decodable, Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case shell, subagent, image, video, codeMode
        /// A kind this app does not know yet. Listed generically.
        case other(String)

        init(rawValue: String) {
            switch rawValue {
            case "shell": self = .shell
            case "subagent": self = .subagent
            case "image": self = .image
            case "video": self = .video
            case "codemode": self = .codeMode
            default: self = .other(rawValue)
            }
        }
    }

    enum Status: Equatable, Sendable {
        case running, completed, error, cancelled
        case other(String)

        init(rawValue: String) {
            switch rawValue {
            case "running": self = .running
            case "completed": self = .completed
            case "error": self = .error
            case "cancelled": self = .cancelled
            default: self = .other(rawValue)
            }
        }
    }

    let id: String
    let sessionID: String
    let kind: Kind
    let status: Status
    let title: String?
    /// Start time, in milliseconds since the Unix epoch.
    let startedAt: Double
    /// End time, in milliseconds since the Unix epoch, once the job ended.
    let completedAt: Double?
    /// Shell jobs: the command being run.
    let command: String?
    /// Subagent jobs: the child session the subagent works in.
    let childSessionID: String?
    /// Subagent jobs: the agent's name.
    let agent: String?
    /// Subagent jobs: what the subagent was asked to do.
    let description: String?

    var isRunning: Bool { status == .running }

    private enum CodingKeys: String, CodingKey {
        case id, sessionID, kind, status, title, time, command, childSessionID, agent, description
    }

    private enum TimeKeys: String, CodingKey {
        case started, completed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        kind = Kind(rawValue: try container.decode(String.self, forKey: .kind))
        status = Status(rawValue: try container.decode(String.self, forKey: .status))
        title = try container.decodeIfPresent(String.self, forKey: .title)
        let time = try container.nestedContainer(keyedBy: TimeKeys.self, forKey: .time)
        startedAt = try time.decode(Double.self, forKey: .started)
        completedAt = try time.decodeIfPresent(Double.self, forKey: .completed)
        command = try container.decodeIfPresent(String.self, forKey: .command)
        childSessionID = try container.decodeIfPresent(String.self, forKey: .childSessionID)
        agent = try container.decodeIfPresent(String.self, forKey: .agent)
        description = try container.decodeIfPresent(String.self, forKey: .description)
    }
}

/// Decodes a job list element by element, skipping malformed jobs so one bad
/// entry never hides the others.
nonisolated struct OCV2LossyJob: Decodable, Sendable {
    let job: OCV2Job?

    init(from decoder: Decoder) throws {
        job = try? OCV2Job(from: decoder)
    }
}
