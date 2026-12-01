import CryptoKit
import Foundation

public struct RepairResult {
    public let project: Project
    public let conversationCount: Int
    public let orderCount: Int
    public let bindingCount: Int
    public let backup: URL
    public let receipt: URL?
}

public struct UndoPlan {
    public let profile: Profile
    public let project: Project
    public let candidates: [Candidate]
    public let backup: URL
    fileprivate let receipt: Receipt
    fileprivate let changes: [Setting: String]

    public var orderCount: Int { candidates.reduce(0) { $0 + $1.orders.count } }
    public var bindingCount: Int { candidates.reduce(0) { $0 + $1.bindingsToRemove.count } }
}

private struct Receipt: Codable, Equatable {
    struct Removed: Codable, Equatable {
        let orders: [OrderReference]
        let bindings: [BindingReference]

        init(_ candidate: Candidate) {
            orders = candidate.orders
            bindings = candidate.bindingsToRemove
        }
    }

    let version: Int
    let sourcePath: String
    let identity: FileIdentity
    let projectID: String
    let ids: [String]
    let backupDigest: Data
    let titles: [String: CandidateTitle]?
    let removals: [String: Removed]?
}

public struct RepairService {
    private let backupDirectory: URL
    private let appIsRunning: () -> Bool

    public init(backupDirectory: URL, appIsRunning: @escaping () -> Bool) {
        self.backupDirectory = backupDirectory
        self.appIsRunning = appIsRunning
    }

    public func projects(in profile: Profile) throws -> [Project] {
        try inspect(profile).snapshot.projects().sorted {
            $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public func scan(
        _ profile: Profile, projectID: String, requested: Set<String> = [], comparison: URL? = nil
    ) throws -> Scan {
        let snapshot = try inspect(profile).snapshot
        let project = try snapshot.uniqueProject(projectID)
        let indexes = LocalIndexes(profile, includeTitles: true)
        let found = try snapshot.candidates(projectID: projectID, requested: requested, indexes: indexes)
        var titles: LocalIndexes.Titles = [:]
        var observations: [String: String] = [:]
        var comparisonIssue: String?
        if let comparison {
            do {
                let historical = try readComparison(comparison)
                if let other = historical.settings {
                    let ranges = try other.orders().filter {
                        $0.range == "chatgpt:" + projectID || Snapshot.isLinked($0.range, to: projectID)
                    }
                    let orderIDs = Set(ranges.flatMap(\.values).flatMap(ConversationID.mentioned))
                    let bindingIDs = Set(try other.bindings().flatMap { ConversationID.mentioned(in: $0.value) })
                    for candidate in found {
                        let order = orderIDs.contains(candidate.id) ? "有排序引用" : "无项目排序引用"
                        let binding = bindingIDs.contains(candidate.id) ? "有绑定" : "无绑定"
                        observations[candidate.id] = "\(order) · \(binding)"
                    }
                }
                titles = historical.titles
            } catch {
                comparisonIssue = error.localizedDescription
            }
        }
        return Scan(project: project, candidates: indexes.presenting(found, comparison: titles),
                    comparison: observations, comparisonIssue: comparisonIssue)
    }

    public func preview(
        _ profile: Profile, projectID: String, ids: Set<String>, comparison: URL? = nil
    ) throws -> RepairPlan {
        let (identity, snapshot) = try inspect(profile)
        let project = try snapshot.uniqueProject(projectID)
        let indexes = LocalIndexes(profile, includeTitles: true)
        let selected = try snapshot.selected(ids, in: projectID, indexes: indexes)
        let historical = comparison.flatMap { try? readComparison($0) }
        let candidates = indexes.presenting(selected, comparison: historical?.titles ?? [:])
        return RepairPlan(profile: profile, project: project, candidates: candidates, identity: identity, watched: snapshot.watched)
    }

    private func readComparison(_ url: URL) throws -> (settings: Snapshot?, titles: LocalIndexes.Titles) {
        if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            let profile = Profile(directory: url)
            let indexes = LocalIndexes(profile, includeTitles: true)
            let legacy = profile.catalog.deletingLastPathComponent().appendingPathComponent("codex-dev.db")
            let titles = indexes.titles.merging((try? LocalIndexes.catalogTitles(legacy)) ?? [:]) { current, _ in current }
            if FileManager.default.fileExists(atPath: profile.database.path) {
                return (try read(profile.database), titles)
            }
            guard !titles.isEmpty else { throw RepairError("历史文件夹中没有找到可读取的对话标题或侧栏设置。") }
            return (nil, titles)
        }
        if ["codex.db", "codex-dev.db"].contains(url.lastPathComponent) {
            return (nil, try LocalIndexes.catalogTitles(url))
        }
        return (try read(url), [:])
    }

    public func repair(_ plan: RepairPlan) throws -> RepairResult {
        var backup: URL?
        do {
            return try mutate(plan.profile, identity: plan.identity) { db, snapshot in
                guard identicalSettings(plan.watched, snapshot.watched) else {
                    throw RepairError("预览涉及的设置已变化，请重新扫描并预览。", userMessage: "数据已变化，请重新扫描并预览。")
                }
                let ids = Set(plan.candidates.map(\.id))
                let candidates = try snapshot.selected(ids, in: plan.project.id, indexes: LocalIndexes(plan.profile))
                let changes = try SidebarEdits.removalChanges(snapshot, candidates: candidates)
                let saved = try createBackup(plan.profile, identity: plan.identity, snapshot: snapshot)
                backup = saved
                let updated = try apply(changes, on: db, before: snapshot)
                try SidebarEdits.verifyRemoved(candidates, projectID: plan.project.id, in: updated)
                try checkCanWrite(plan.profile, identity: plan.identity)
                let titles = Dictionary(uniqueKeysWithValues: plan.candidates.compactMap { candidate in
                    candidate.title.map { (candidate.id, $0) }
                })
                let receipt = Receipt(
                    version: 2, sourcePath: plan.profile.database.path, identity: plan.identity,
                    projectID: plan.project.id, ids: ids.sorted(), backupDigest: try digest(saved),
                    titles: titles.isEmpty ? nil : titles,
                    removals: Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, Receipt.Removed($0)) })
                )
                let receiptURL = saved.deletingLastPathComponent().appendingPathComponent("undo.json")
                try JSONEncoder().encode(receipt).write(to: receiptURL, options: .atomic)
                try checkCanWrite(plan.profile, identity: plan.identity)
                return RepairResult(
                    project: plan.project, conversationCount: plan.candidates.count, orderCount: plan.orderCount, bindingCount: plan.bindingCount,
                    backup: saved, receipt: receiptURL
                )
            }
        } catch {
            throw withBackup(error, backup: backup)
        }
    }

    public func previewUndo(_ receiptURL: URL, for profile: Profile) throws -> UndoPlan {
        let receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: receiptURL))
        let backup = receiptURL.deletingLastPathComponent().appendingPathComponent(profile.database.lastPathComponent)
        let (identity, snapshot) = try inspect(profile)
        guard [1, 2].contains(receipt.version), receipt.sourcePath == profile.database.path,
              receipt.identity == identity, try digest(backup) == receipt.backupDigest else {
            throw RepairError("撤销记录、原始备份或当前数据库无法匹配。")
        }
        return try undoPlan(receipt, backup: backup, profile: profile, current: snapshot)
    }

    public func undo(_ plan: UndoPlan) throws -> RepairResult {
        var backup: URL?
        do {
            return try mutate(plan.profile, identity: plan.receipt.identity) { db, snapshot in
                guard try digest(plan.backup) == plan.receipt.backupDigest else {
                    throw RepairError("原始备份已变化。")
                }
                let refreshed = try undoPlan(plan.receipt, backup: plan.backup, profile: plan.profile, current: snapshot)
                guard identicalSettings(plan.changes, refreshed.changes) else {
                    throw RepairError("撤销涉及的设置已变化，请重新预览。")
                }
                let saved = try createBackup(plan.profile, identity: plan.receipt.identity, snapshot: snapshot)
                backup = saved
                _ = try apply(refreshed.changes, on: db, before: snapshot)
                try checkCanWrite(plan.profile, identity: plan.receipt.identity)
                return RepairResult(
                    project: refreshed.project, conversationCount: refreshed.candidates.count, orderCount: refreshed.orderCount, bindingCount: refreshed.bindingCount,
                    backup: saved, receipt: nil
                )
            }
        } catch {
            throw withBackup(error, backup: backup)
        }
    }

    private func read(_ url: URL) throws -> Snapshot {
        let db = try Database(url)
        return try db.transaction {
            try db.validateSettings()
            return try Snapshot(settings: db.settings())
        }
    }

    private func inspect(_ profile: Profile) throws -> (identity: FileIdentity, snapshot: Snapshot) {
        let identity = try FileIdentity(profile.database)
        let snapshot = try read(profile.database)
        guard try FileIdentity(profile.database) == identity else { throw RepairError("数据库文件已更换，请重新选择目录。", userMessage: "这份数据已更换，请重新打开。") }
        return (identity, snapshot)
    }

    private func mutate<T>(
        _ profile: Profile, identity: FileIdentity, _ body: (Database, Snapshot) throws -> T
    ) throws -> T {
        try checkCanWrite(profile, identity: identity)
        let db = try Database(profile.database, .write)
        return try db.transaction(write: true) {
            try checkCanWrite(profile, identity: identity)
            try db.validateSettings()
            return try body(db, Snapshot(settings: db.settings()))
        }
    }

    private func checkCanWrite(_ profile: Profile, identity: FileIdentity) throws {
        guard !appIsRunning() else {
            throw RepairError("请用 ⌘Q 完全退出 ChatGPT 和 Codex 桌面应用，再执行修复或撤销。",
                              userMessage: "请用 ⌘Q 退出 ChatGPT 和 Codex，再重试。")
        }
        guard try FileIdentity(profile.database) == identity else {
            throw RepairError("数据库文件已更换，请重新选择目录。", userMessage: "这份数据已更换，请重新打开。")
        }
    }

    private func createBackup(_ profile: Profile, identity: FileIdentity, snapshot: Snapshot) throws -> URL {
        let folder = backupDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let url = folder.appendingPathComponent(profile.database.lastPathComponent)
        // BEGIN IMMEDIATE keeps other writers out. The backup reads the committed
        // source from a separate connection, before this transaction changes rows.
        let source = try Database(profile.database)
        try source.backup(to: url)
        let copy = try read(url)
        guard try FileIdentity(profile.database) == identity,
              identicalSettings(copy.settings, snapshot.settings) else {
            throw RepairError("备份内容与事务开始时的设置不一致。")
        }
        return url
    }

    private func apply(_ changes: [Setting: String], on db: Database, before: Snapshot) throws -> Snapshot {
        guard changes[Snapshot.currentOrders] != nil,
              changes.keys.allSatisfy({ row in
                  row == Snapshot.currentOrders
                      || (row.key == Snapshot.bindingsKey && row.scope.hasPrefix(Snapshot.bindingScopePrefix))
              }) else {
            throw RepairError("操作超出了可确认的侧栏排序和绑定范围。")
        }
        var expected = before.settings
        for (key, value) in changes.sorted(by: { $0.key.key < $1.key.key }) {
            guard let old = expected[key], !old.utf8.elementsEqual(value.utf8) else {
                throw RepairError("操作没有生成预期的设置改动。")
            }
            try db.update(key, from: old, to: value)
            expected[key] = value
        }
        let written = try db.settings()
        guard identicalSettings(written, expected) else { throw RepairError("写入后核对发现预期之外的设置改动。") }
        try db.checkIntegrity()
        return Snapshot(settings: written)
    }

    private func undoPlan(_ receipt: Receipt, backup: URL, profile: Profile, current: Snapshot) throws -> UndoPlan {
        let original = try read(backup)
        let ids = Set(receipt.ids)
        let project = try current.uniqueProject(receipt.projectID)
        _ = try original.uniqueProject(receipt.projectID)
        let candidates = try original.selected(ids, in: receipt.projectID, indexes: nil).map { candidate in
            var candidate = candidate
            candidate.title = receipt.titles?[candidate.id]
            return candidate
        }
        if receipt.version == 2 {
            let expected = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, Receipt.Removed($0)) })
            guard receipt.removals == expected else { throw RepairError("撤销记录与原始备份中的条目不符。") }
        } else {
            guard candidates.allSatisfy({ $0.bindingsToRemove.count == 1 }) else {
                throw RepairError("原始备份与这份撤销记录的版本不符。")
            }
        }
        try SidebarEdits.verifyRemoved(candidates, projectID: project.id, in: current)
        let changes = try SidebarEdits.restorationChanges(original: original, current: current, candidates: candidates)
        let restored = Snapshot(settings: current.settings.merging(changes) { _, new in new })
        try SidebarEdits.verifyRestored(candidates, projectID: project.id, in: restored)
        return UndoPlan(profile: profile, project: project, candidates: candidates, backup: backup, receipt: receipt, changes: changes)
    }

    private func digest(_ file: URL) throws -> Data {
        _ = try FileIdentity(file)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        return Data(hash.finalize())
    }

    private func withBackup(_ error: Error, backup: URL?) -> Error {
        guard let backup else { return error }
        return RepairError(error.localizedDescription, userMessage: (error as? RepairError)?.userMessage, backup: backup)
    }
}
