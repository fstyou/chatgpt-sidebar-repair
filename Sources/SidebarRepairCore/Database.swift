import CSQLite
import Foundation

public struct RepairError: LocalizedError {
    public let message: String

    public let userMessage: String?
    public let backup: URL?

    public init(_ message: String, userMessage: String? = nil, backup: URL? = nil) {
        self.message = message
        self.userMessage = userMessage
        self.backup = backup
    }

    public var errorDescription: String? { message }
}

struct Setting: Hashable, Codable {
    let scope: String
    let key: String
}

struct FileIdentity: Codable, Equatable {
    let volume: UInt64
    let inode: UInt64

    init(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw RepairError("需要可读取的普通 SQLite 文件。")
        }
        self.volume = volume.uint64Value
        self.inode = inode.uint64Value
    }
}

final class Database {
    private let handle: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    enum Access { case read, write, create }

    init(_ url: URL, _ access: Access = .read) throws {
        var db: OpaquePointer?
        let flags: Int32
        switch access {
        case .read: flags = SQLITE_OPEN_READONLY
        case .write: flags = SQLITE_OPEN_READWRITE
        case .create: flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        }
        let code = sqlite3_open_v2(url.path, &db, flags, nil)
        guard code == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite \(code)"
            sqlite3_close(db)
            throw RepairError("无法打开 \(url.lastPathComponent)（\(message)）。")
        }
        handle = db
        sqlite3_busy_timeout(db, 1500)
    }

    deinit { sqlite3_close(handle) }

    private var failure: RepairError {
        RepairError("SQLite 操作失败（\(String(cString: sqlite3_errmsg(handle)))）。")
    }

    func run(_ sql: String, _ parameters: [String] = []) throws {
        try statement(sql, parameters) {
            guard sqlite3_step($0) == SQLITE_DONE else { throw failure }
        }
    }

    func query(_ sql: String, _ parameters: [String] = []) throws -> [[String]] {
        try statement(sql, parameters) { statement in
            var rows: [[String]] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_DONE:
                    return rows
                case SQLITE_ROW:
                    rows.append(try (0..<sqlite3_column_count(statement)).map { column in
                        guard let bytes = sqlite3_column_text(statement, column) else { return "" }
                        let buffer = UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column)))
                        guard let value = String(bytes: buffer, encoding: .utf8) else {
                            throw RepairError("数据库含有无效的 UTF-8 文本。")
                        }
                        return value
                    })
                default:
                    throw failure
                }
            }
        }
    }

    private func statement<T>(_ sql: String, _ parameters: [String], _ body: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in parameters.enumerated() {
            let result = value.withCString {
                sqlite3_bind_text(statement, Int32(offset + 1), $0, Int32(value.utf8.count), Self.transient)
            }
            guard result == SQLITE_OK else { throw failure }
        }
        return try body(statement)
    }

    func transaction<T>(write: Bool = false, _ body: () throws -> T) throws -> T {
        try run(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let value = try body()
            try run("COMMIT")
            return value
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func validateSettings() throws {
        let columns = try query("PRAGMA table_xinfo(settings)")
        let expected = [["scope", "1"], ["key", "2"], ["value", "0"]]
        let layout = columns.map { [$0[1], $0[5]] }
        let table = try query("PRAGMA table_list(settings)")
        guard layout == expected,
              columns.allSatisfy({ $0[2].uppercased() == "TEXT" && $0[3] == "1" && $0[6] == "0" }),
              table.contains(where: { $0[0] == "main" && $0[2] == "table" && $0[4] == "1" }),
              try query("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND tbl_name='settings'").isEmpty,
              try query("PRAGMA foreign_key_list(settings)").isEmpty else {
            throw RepairError("settings 表的结构与首版支持的结构不符。")
        }
    }

    func settings() throws -> [Setting: String] {
        var result: [Setting: String] = [:]
        for row in try query("SELECT scope, key, value, typeof(scope), typeof(key), typeof(value) FROM settings") {
            guard row[3...] == ["text", "text", "text"][...],
                  result.updateValue(row[2], forKey: Setting(scope: row[0], key: row[1])) == nil else {
                throw RepairError("settings 含有非文本值或无法唯一识别的键。")
            }
        }
        return result
    }

    func update(_ row: Setting, from old: String, to new: String) throws {
        try run("UPDATE settings SET value = ? WHERE scope = ? AND key = ? AND value = ?", [new, row.scope, row.key, old])
        guard sqlite3_changes(handle) == 1 else { throw RepairError("设置已变化，请重新扫描并预览。") }
    }

    func checkIntegrity() throws {
        guard try query("PRAGMA integrity_check") == [["ok"]] else {
            throw RepairError("SQLite 完整性检查未通过。")
        }
    }

    func backup(to url: URL) throws {
        let target = try Database(url, .create)
        guard let backup = sqlite3_backup_init(target.handle, "main", handle, "main") else {
            throw target.failure
        }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else { throw target.failure }
        guard try target.query("PRAGMA journal_mode=DELETE") == [["delete"]] else {
            throw RepairError("无法将备份保存为独立的 SQLite 文件。")
        }
        try target.checkIntegrity()
    }
}

func identicalSettings(_ left: [Setting: String], _ right: [Setting: String]) -> Bool {
    left.count == right.count && left.allSatisfy { row, value in
        right[row].map { $0.utf8.elementsEqual(value.utf8) } ?? false
    }
}
