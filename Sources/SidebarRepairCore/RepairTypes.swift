import Foundation

public struct Project: Identifiable, Hashable, Codable {
    public let id: String
    public let name: String
}

public struct Profile: Equatable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory.standardizedFileURL.resolvingSymlinksInPath()
    }

    public static func defaultProfile(in home: URL) -> Profile? {
        let directory = home.appendingPathComponent(".codex", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return Profile(directory: directory)
    }

    public var database: URL { directory.appendingPathComponent(".codex-global-state.sqlite") }
    var state: URL { directory.appendingPathComponent("state_5.sqlite") }
    var catalog: URL { directory.appendingPathComponent("sqlite/codex.db") }
}

public struct OrderReference: Hashable, Codable {
    public let scope: String
    public let range: String
    public let value: String
    let row: Setting
    let index: Int
}

public struct BindingReference: Hashable, Codable {
    public let scope: String
    public let key: String
    public let value: String
    let row: Setting
    let index: Int
}

public enum IndexStatus: Equatable {
    case absent, present, unavailable(String)

    public var label: String {
        switch self {
        case .absent: return "未找到匹配"
        case .present: return "有匹配行"
        case .unavailable(let reason): return "无法检查（\(reason)）"
        }
    }
}

public struct CandidateTitle: Codable, Equatable {
    public enum Source: String, Codable { case local, comparison }

    public let text: String
    public let source: Source
}

public struct Candidate: Identifiable {
    public let id: String
    public let orders: [OrderReference]
    public let bindings: [BindingReference]
    public let bindingsToRemove: [BindingReference]
    public let state: IndexStatus
    public let catalog: IndexStatus
    public let issues: [String]
    public internal(set) var title: CandidateTitle?

    public var canRepair: Bool { issues.isEmpty }
    public var removesOnlyOrders: Bool { canRepair && bindingsToRemove.isEmpty }
    public var hasLocalConversation: Bool { state == .present || catalog == .present }

    public var reason: String? {
        if hasLocalConversation { return "找到对应的本地对话。" }
        if state != .absent || catalog != .absent { return "暂时无法核对本地对话。" }
        return issues.first
    }
}

public struct RepairPlan {
    public let profile: Profile
    public let project: Project
    public let candidates: [Candidate]
    let identity: FileIdentity
    let watched: [Setting: String]

    public var orderCount: Int { candidates.reduce(0) { $0 + $1.orders.count } }
    public var bindingCount: Int { candidates.reduce(0) { $0 + $1.bindingsToRemove.count } }
}

public struct Scan {
    public let project: Project
    public let candidates: [Candidate]
    public let comparison: [String: String]
    public let comparisonIssue: String?
}
