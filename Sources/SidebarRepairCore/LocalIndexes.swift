import Foundation

struct LocalIndexes {
    typealias Titles = [String: Set<String>]

    struct Index {
        let ids: Set<String>
        let titles: Titles
    }

    let state: Result<Index, Error>
    let catalog: Result<Index, Error>

    init(_ profile: Profile, includeTitles: Bool = false) {
        state = Self.read(profile.state, table: "threads", column: "id", titleColumns: ["title"], includeTitles: includeTitles)
        catalog = Self.catalogIndex(profile.catalog, includeTitles: includeTitles)
    }

    static func catalogTitles(_ url: URL) throws -> Titles {
        try catalogIndex(url, includeTitles: true).get().titles
    }

    private static func catalogIndex(_ url: URL, includeTitles: Bool) -> Result<Index, Error> {
        read(url, table: "local_thread_catalog", column: "thread_id",
             titleColumns: ["display_title", "title"], includeTitles: includeTitles)
    }

    private static func read(
        _ url: URL, table: String, column: String, titleColumns: [String], includeTitles: Bool
    ) -> Result<Index, Error> {
        Result {
            let db = try Database(url)
            return try db.transaction {
                let columns = try db.query("PRAGMA table_info(\(table))").map { $0[1] }
                guard try db.query("SELECT 1 FROM sqlite_schema WHERE type='table' AND name=?", [table]) == [["1"]],
                      columns.contains(column) else {
                    throw RepairError("\(table).\(column) 不可用。")
                }
                let rows = try db.query("SELECT \(column), typeof(\(column)) FROM \(table)")
                guard rows.allSatisfy({ $0[1] == "text" }) else {
                    throw RepairError("\(table).\(column) 含非文本 ID。")
                }
                var titles: Titles = [:]
                if includeTitles, let titleColumn = titleColumns.first(where: columns.contains),
                   let entries = try? db.query("""
                       SELECT \(column), \(titleColumn) FROM \(table)
                       WHERE typeof(\(titleColumn)) = 'text' AND length(CAST(\(titleColumn) AS BLOB)) <= 16384
                       """) {
                    for row in entries {
                        guard let id = ConversationID.reference(row[0].lowercased()) else { continue }
                        let title = row[1].split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        if !title.isEmpty { titles[id, default: []].insert(title) }
                    }
                }
                return Index(ids: Set(rows.map { $0[0].lowercased() }), titles: titles)
            }
        }
    }

    func match(_ index: Result<Index, Error>, ids: Set<String>) -> IndexStatus {
        switch index {
        case .success(let known): return known.ids.isDisjoint(with: ids) ? .absent : .present
        case .failure(let error): return .unavailable(error.localizedDescription)
        }
    }

    var titles: Titles {
        let stateTitles = (try? state.get())?.titles ?? [:]
        let catalogTitles = (try? catalog.get())?.titles ?? [:]
        return catalogTitles.merging(stateTitles) { displayed, _ in displayed }
    }

    func presenting(_ candidates: [Candidate], comparison: Titles) -> [Candidate] {
        let current = titles
        return candidates.map { candidate in
            var candidate = candidate
            let localTitles = current[candidate.id] ?? []
            let options = localTitles.isEmpty ? comparison[candidate.id] ?? [] : localTitles
            guard options.count == 1, let title = options.first else { return candidate }
            let compact = title.count > 160 ? String(title.prefix(160)) + "…" : title
            candidate.title = CandidateTitle(text: compact, source: localTitles.isEmpty ? .comparison : .local)
            return candidate
        }
    }
}
