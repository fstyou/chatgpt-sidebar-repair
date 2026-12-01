import Foundation

enum SidebarEdits {
    static func removalChanges(_ snapshot: Snapshot, candidates: [Candidate]) throws -> [Setting: String] {
        let ordersRow = Snapshot.currentOrders
        let orders = candidates.flatMap(\.orders)
        guard !orders.isEmpty, orders.allSatisfy({ $0.row == ordersRow }),
              let value = snapshot.settings[ordersRow] else {
            throw RepairError("项目排序设置已缺失。")
        }
        let document = try JSONDocument(value)
        let edits = try Dictionary(grouping: orders, by: \.range).flatMap { range, hits in
            guard let array = document.root[range]?["threadIds"]?.array,
                  hits.allSatisfy({ array.indices.contains($0.index) && array[$0.index].string == $0.value }) else {
                throw RepairError("项目排序记录与预览不符。")
            }
            return JSONDocument.removals(Set(hits.map(\.index)), from: array.map(\.span))
        }
        var changes = [ordersRow: try document.applying(edits)]
        for (row, hits) in Dictionary(grouping: candidates.flatMap(\.bindingsToRemove), by: \.row) {
            guard let value = snapshot.settings[row] else { throw RepairError("绑定设置已缺失。") }
            let document = try JSONDocument(value)
            let spans = document.root.object?.map(\.span) ?? []
            changes[row] = try document.applying(JSONDocument.removals(Set(hits.map(\.index)), from: spans))
        }
        return changes
    }

    static func verifyRemoved(_ candidates: [Candidate], projectID: String, in snapshot: Snapshot) throws {
        let ids = Set(candidates.map(\.id))
        let removedBindings = Set(candidates.filter { !$0.bindingsToRemove.isEmpty }.map(\.id))
        let current = try snapshot.candidates(projectID: projectID, requested: ids, indexes: nil)
        guard current.allSatisfy({ candidate in
            !ids.contains(candidate.id) || (
                candidate.orders.isEmpty && (!removedBindings.contains(candidate.id) || candidate.bindings.isEmpty)
            )
        }) else {
            throw RepairError("侧栏记录仍存在，可能已被 ChatGPT 重新同步。")
        }
    }

    static func verifyRestored(_ candidates: [Candidate], projectID: String, in snapshot: Snapshot) throws {
        let ids = Set(candidates.map(\.id))
        let current = try snapshot.candidates(projectID: projectID, requested: ids, indexes: nil)
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        for original in candidates {
            guard let restored = byID[original.id],
                  Dictionary(grouping: restored.orders, by: \.range).mapValues({ $0.map(\.value) })
                    == Dictionary(grouping: original.orders, by: \.range).mapValues({ $0.map(\.value) }),
                  original.bindingsToRemove.allSatisfy({ expected in
                      restored.bindings.contains { $0.row == expected.row && $0.key == expected.key && $0.value == expected.value }
                  }) else {
                throw RepairError("无法在原位置恢复侧栏记录。")
            }
        }
    }

    static func restorationChanges(
        original: Snapshot, current: Snapshot, candidates: [Candidate]
    ) throws -> [Setting: String] {
        var changes: [Setting: String] = [:]
        for (row, hits) in Dictionary(grouping: candidates.flatMap(\.orders), by: \.row) {
            guard let old = original.settings[row], let new = current.settings[row] else {
                throw RepairError("原排序设置已缺失，无法撤销。")
            }
            let source = try JSONDocument(old)
            let target = try JSONDocument(new)
            let edits = try Dictionary(grouping: hits, by: \.range).flatMap { range, group in
                guard let oldArray = source.root[range]?["threadIds"]?.array,
                      let newArray = target.root[range]?["threadIds"], let current = newArray.array else {
                    throw RepairError("原排序范围已缺失，无法撤销。")
                }
                return try orderInsertions(
                    source: source, before: oldArray, removed: Set(group.map(\.index)), current: current, container: newArray
                )
            }
            changes[row] = try target.applying(edits)
        }

        for (row, hits) in Dictionary(grouping: candidates.flatMap(\.bindingsToRemove), by: \.row) {
            guard let old = original.settings[row], let new = current.settings[row] else {
                throw RepairError("原绑定设置已缺失，无法撤销。")
            }
            let source = try JSONDocument(old)
            let target = try JSONDocument(new)
            guard let members = source.root.object, let existing = target.root.object,
                  Set(existing.map(\.key)).isDisjoint(with: hits.map(\.key)) else {
                throw RepairError("原绑定键现在已有值，无法撤销。")
            }
            let payload = hits.sorted { $0.index < $1.index }.map { source.text(members[$0.index].span) }
            let edit = JSONDocument.inserting(payload, before: existing.count, in: existing.map(\.span), container: target.root)
            changes[row] = try target.applying([edit])
        }
        return changes
    }

    private static func orderInsertions(
        source: JSONDocument, before: [JSONDocument.Value], removed: Set<Int>,
        current: [JSONDocument.Value], container: JSONDocument.Value
    ) throws -> [JSONDocument.Edit] {
        let retained = before.enumerated().filter { !removed.contains($0.offset) }.compactMap { $0.element.string }
        let currentValues = current.compactMap(\.string)
        let conflict = RepairError("原数组成员已移动、重复或缺失，无法确定恢复位置。")
        guard retained.count == before.count - removed.count, currentValues.count == current.count else {
            throw conflict
        }

        // Earliest and latest subsequence matches must agree. This also permits
        // duplicate surviving entries when their original positions are unambiguous.
        var anchors: [Int] = []
        var lowerBound = 0
        for value in retained {
            guard let match = currentValues[lowerBound...].firstIndex(of: value) else { throw conflict }
            anchors.append(match)
            lowerBound = match + 1
        }
        var upperBound = current.count
        for (value, anchor) in zip(retained.reversed(), anchors.reversed()) {
            guard currentValues[..<upperBound].lastIndex(of: value) == anchor else { throw conflict }
            upperBound = anchor
        }

        let spans = current.map(\.span)
        var edits: [JSONDocument.Edit] = []
        var payload: [String] = []
        var anchorIndex = 0
        for (index, item) in before.enumerated() {
            if removed.contains(index) {
                payload.append(source.text(item.span))
            } else {
                if !payload.isEmpty {
                    edits.append(JSONDocument.inserting(payload, before: anchors[anchorIndex], in: spans, container: container))
                    payload.removeAll()
                }
                anchorIndex += 1
            }
        }
        if !payload.isEmpty {
            edits.append(JSONDocument.inserting(payload, before: (anchors.last ?? -1) + 1, in: spans, container: container))
        }
        return edits
    }
}
