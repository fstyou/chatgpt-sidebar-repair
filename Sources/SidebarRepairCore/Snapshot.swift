import Foundation

struct Snapshot {
    static let projectsKey = "chatgpt-sidebar-state-v2"
    static let ordersKey = "sidebar-project-thread-orders"
    static let bindingsKey = "client-thread-bindings-v1"
    static let currentOrders = Setting(scope: "global", key: ordersKey)
    static let watchedKeys: Set = [projectsKey, ordersKey, bindingsKey]
    static let bindingKeyPrefix = "local-chatgpt:"
    static let bindingScopePrefix = "electron-owner-atoms:"

    struct Order {
        let row: Setting
        let range: String
        let values: [String]
    }

    let settings: [Setting: String]

    var watched: [Setting: String] { settings.filter { Self.watchedKeys.contains($0.key.key) } }

    func documents(for key: String) throws -> [(Setting, JSONDocument)] {
        try settings.filter { $0.key.key == key }.sorted { $0.key.scope < $1.key.scope }.map { row, value in
            do {
                let doc = try JSONDocument(value)
                guard doc.root.object != nil else { throw RepairError("预期 JSON 对象。") }
                return (row, doc)
            } catch {
                throw RepairError("\(key)（\(row.scope)）结构无法识别。\(error.localizedDescription)")
            }
        }
    }

    func projects() throws -> [Project] {
        let docs = try documents(for: Self.projectsKey)
        guard !docs.isEmpty else { throw RepairError("找不到 \(Self.projectsKey)。") }
        var projects: [Project] = []
        for (_, doc) in docs {
            for account in doc.root.object ?? [] {
                guard let list = account.value["projects"] else { continue }
                guard let array = list.array else { throw RepairError("项目列表的结构无法识别。") }
                for item in array {
                    guard let id = item["id"]?.string, let name = item["name"]?.string,
                          id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
                        throw RepairError("项目缺少可识别的名称或 ID。")
                    }
                    projects.append(Project(id: id, name: name))
                }
            }
        }
        return projects
    }

    func uniqueProject(_ id: String) throws -> Project {
        let matches = try projects().filter { $0.id == id }
        guard matches.count == 1, let project = matches.first else {
            throw RepairError("无法唯一定位项目 \(id)。")
        }
        return project
    }

    func orders() throws -> [Order] {
        try documents(for: Self.ordersKey).flatMap { row, doc in
            try (doc.root.object ?? []).map { member in
                guard let array = member.value["threadIds"],
                      let elements = array.array else {
                    throw RepairError("排序范围 \(member.key) 缺少可识别的 threadIds 数组。")
                }
                let values = elements.compactMap(\.string)
                guard values.count == elements.count else {
                    throw RepairError("排序范围 \(member.key) 含有非文本对话 ID。")
                }
                return Order(row: row, range: member.key, values: values)
            }
        }
    }

    func bindings() throws -> [BindingReference] {
        try documents(for: Self.bindingsKey).flatMap { row, doc in
            try (doc.root.object ?? []).enumerated().map { index, member in
                guard let value = member.value.string else {
                    throw RepairError("绑定 \(member.key) 的值不是首版支持的文本 ID。")
                }
                return BindingReference(scope: row.scope, key: member.key, value: value, row: row, index: index)
            }
        }
    }

    static func isLinked(_ range: String, to project: String) -> Bool {
        linkedProjectTokens(in: range).contains(project)
    }

    private static func linkedProjectTokens(in range: String) -> Set<String> {
        let prefix = "linked:"
        guard range.hasPrefix(prefix) else { return [] }
        let tokens = range.dropFirst(prefix.count).utf8.split { byte in
            switch byte {
            case 45, 48...57, 65...90, 95, 97...122: return false
            default: return true
            }
        }
        return Set(tokens.map { String(decoding: $0, as: UTF8.self) })
    }

    func candidates(projectID: String, requested: Set<String>, indexes: LocalIndexes?) throws -> [Candidate] {
        let knownProjectIDs = Set(try projects().map(\.id))
        let orders = try orders()
        let bindings = try bindings()
        let current = "chatgpt:" + projectID
        var ids = requested
        var orderHits: [String: [OrderReference]] = [:]
        var otherOccurrences: Set<String> = []
        for order in orders {
            let linkedProjects = Self.linkedProjectTokens(in: order.range).intersection(knownProjectIDs)
            let belongsToProject = order.range == current || linkedProjects.contains(projectID)
            let canEditRange = order.row == Self.currentOrders
                && (order.range == current || linkedProjects == [projectID])
            for (index, value) in order.values.enumerated() {
                if let id = ConversationID.reference(value), canEditRange {
                    ids.insert(id)
                    orderHits[id, default: []].append(
                        OrderReference(scope: order.row.scope, range: order.range, value: value, row: order.row, index: index)
                    )
                } else {
                    let mentions = ConversationID.mentioned(in: value)
                    otherOccurrences.formUnion(mentions)
                    if belongsToProject { ids.formUnion(mentions) }
                }
            }
        }

        var bindingHits: [String: [BindingReference]] = [:]
        for binding in bindings {
            let exact = ConversationID.normalize(binding.value)
            for id in exact.map({ Set([$0]) }) ?? ConversationID.mentioned(in: binding.value) {
                bindingHits[id, default: []].append(binding)
            }
        }

        return ids.sorted().map { id in
            let hits = orderHits[id, default: []]
            let matches = bindingHits[id, default: []]
            let removableBindings = hits.isEmpty || otherOccurrences.contains(id) || matches.count != 1
                ? [] : matches.filter { Self.isSupported($0, id: id) }
            var issues: [String] = []
            if hits.isEmpty { issues.append("这个项目里没有可确认的侧栏记录。") }
            var lookup: Set<String> = [id, ConversationID.legacyPrefix + id, Self.bindingKeyPrefix + id]
            for binding in matches {
                lookup.insert(binding.key.lowercased())
                if binding.key.hasPrefix(Self.bindingKeyPrefix) {
                    lookup.insert(String(binding.key.dropFirst(Self.bindingKeyPrefix.count)).lowercased())
                }
            }
            let state = indexes.map { $0.match($0.state, ids: lookup) } ?? .absent
            let catalog = indexes.map { $0.match($0.catalog, ids: lookup) } ?? .absent
            if state == .present || catalog == .present {
                issues.append("找到对应的本地对话。")
            } else if state != .absent || catalog != .absent {
                issues.append("暂时无法核对本地对话。")
            }
            return Candidate(id: id, orders: hits, bindings: matches, bindingsToRemove: removableBindings,
                             state: state, catalog: catalog, issues: issues)
        }
    }

    private static func isSupported(_ binding: BindingReference, id: String) -> Bool {
        let local = binding.key.dropFirst(bindingKeyPrefix.count)
        return binding.scope.hasPrefix(bindingScopePrefix) && binding.scope.count > bindingScopePrefix.count
            && binding.key.hasPrefix(bindingKeyPrefix) && !local.isEmpty
            && ConversationID.normalize(binding.value) == id
    }

    func selected(_ ids: Set<String>, in project: String, indexes: LocalIndexes?) throws -> [Candidate] {
        guard !ids.isEmpty, ids.allSatisfy({ ConversationID.normalize($0) == $0 }) else {
            throw RepairError("请选择至少一个有效的目标对话。")
        }
        let selection = try candidates(projectID: project, requested: ids, indexes: indexes).filter { ids.contains($0.id) }
        guard selection.allSatisfy(\.canRepair) else {
            let issues = selection.filter { !$0.canRepair }.map { $0.id + " · " + $0.issues.joined(separator: " ") }
            throw RepairError(issues.joined(separator: "\n"), userMessage: "所选条目已无法删除，请重新扫描。")
        }
        return selection
    }
}
