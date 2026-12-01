import Foundation
import XCTest
@testable import SidebarRepairCore

final class RepairServiceTests: XCTestCase {
    func testDefaultProfileOpensExistingCodexDirectoryReadOnly() throws {
        let fixture = try Fixture()
        let home = fixture.directory
        let codex = home.appendingPathComponent(".codex", isDirectory: true)

        XCTAssertNil(Profile.defaultProfile(in: home))
        try Data().write(to: codex)
        XCTAssertNil(Profile.defaultProfile(in: home))
        try FileManager.default.removeItem(at: codex)
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: false)
        let profile = try XCTUnwrap(Profile.defaultProfile(in: home))
        XCTAssertThrowsError(try fixture.service.projects(in: profile))
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.database.path))

        try FileManager.default.copyItem(at: fixture.profile.database, to: profile.database)
        let before = try Data(contentsOf: profile.database)
        XCTAssertEqual(try fixture.service.projects(in: profile).map(\.id), ["project-a", "project-ab"])
        XCTAssertEqual(try Data(contentsOf: profile.database), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.backups.path), [])
    }

    func testScanPreviewRepairAndUndoPreserveUnrelatedChanges() throws {
        let fixture = try Fixture()
        let sameName = try fixture.service.projects(in: fixture.profile)
        XCTAssertEqual(sameName.map(\.name), ["课程", "课程"])
        XCTAssertEqual(sameName.map(\.id), ["project-a", "project-ab"])

        let scan = try fixture.service.scan(fixture.profile, projectID: "project-a")
        XCTAssertEqual(Set(scan.candidates.map(\.id)), [Fixture.first, Fixture.second, Fixture.normal])
        XCTAssertFalse(try XCTUnwrap(scan.candidates.first { $0.id == Fixture.normal }).canRepair)
        XCTAssertTrue(try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first }).canRepair)
        XCTAssertEqual(try fixture.service.scan(fixture.profile, projectID: "project-ab").candidates.map(\.id), [Fixture.other])
        let before = try fixture.settings()
        let state = try Data(contentsOf: fixture.profile.state)
        let catalog = try Data(contentsOf: fixture.profile.catalog)

        let plan = try fixture.preview()
        XCTAssertEqual(plan.orderCount, 4)
        XCTAssertEqual(plan.bindingCount, 2)
        XCTAssertTrue(identicalSettings(try fixture.settings(), before))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.backups.path), [])

        let result = try fixture.service.repair(plan)
        let after = try fixture.settings()
        XCTAssertEqual(after.count, 125)
        let changed = Set(after.keys.filter { after[$0] != before[$0] })
        XCTAssertEqual(changed, [Snapshot.currentOrders, Fixture.bindingRow])
        XCTAssertTrue(identicalSettings(try Database(result.backup).settings(), before))
        try Database(fixture.profile.database).checkIntegrity()
        XCTAssertEqual(try Data(contentsOf: fixture.profile.state), state)
        XCTAssertEqual(try Data(contentsOf: fixture.profile.catalog), catalog)
        let updated = try XCTUnwrap(after[Snapshot.currentOrders])
        XCTAssertTrue(updated.contains(#""tag": 1.25000e+05"#))
        XCTAssertTrue(updated.contains(#""meta": {"label":"\u8bfe\u7a0b"}"#))
        XCTAssertTrue(updated.contains("\n    \"chatgpt:project-ab\""))
        XCTAssertFalse(updated.contains(Fixture.first))
        XCTAssertFalse(updated.contains(Fixture.second))
        XCTAssertEqual(try Snapshot(settings: after).bindings().map(\.value), [Fixture.normal])

        let comparison = try fixture.service.scan(
            fixture.profile, projectID: "project-a", requested: [Fixture.first], comparison: result.backup
        )
        XCTAssertEqual(comparison.comparison[Fixture.first], "有排序引用 · 有绑定")

        let anchor = "\"\(Fixture.normal)\"]"
        let newOrder = updated.replacingOccurrences(of: anchor, with: "\"\(Fixture.normal)\",\"\(Fixture.added)\"]")
        try fixture.set(Snapshot.currentOrders, newOrder)
        let newBinding = try XCTUnwrap(after[Fixture.bindingRow]).replacingOccurrences(
            of: "}", with: ",\"local-chatgpt:new-local\":\"\(Fixture.added)\"}"
        )
        try fixture.set(Fixture.bindingRow, newBinding)
        try fixture.set(Setting(scope: "global", key: "unrelated-0"), "updated after repair")

        let receipt = try XCTUnwrap(result.receipt)
        let undo = try fixture.service.previewUndo(receipt, for: fixture.profile)
        let undone = try fixture.service.undo(undo)
        XCTAssertEqual(undone.orderCount, 4)
        XCTAssertEqual(undone.bindingCount, 2)
        let restored = try fixture.settings()
        let snapshot = Snapshot(settings: restored)
        let orders = try snapshot.orders()
        XCTAssertEqual(orders.first { $0.range == "chatgpt:project-a" }?.values,
                       [Fixture.first, Fixture.normal, Fixture.second, Fixture.added])
        XCTAssertEqual(orders.first { $0.range == Fixture.legacyRange }?.values,
                       [Fixture.legacy(Fixture.second), Fixture.legacy(Fixture.first)])
        XCTAssertEqual(Set(try snapshot.bindings().map(\.value)),
                       [Fixture.first, Fixture.second, Fixture.normal, Fixture.added])
        XCTAssertEqual(restored[Setting(scope: "global", key: "unrelated-0")], "updated after repair")
        XCTAssertTrue(identicalSettings(try Database(undone.backup).settings(), restored.merging([Snapshot.currentOrders: newOrder, Fixture.bindingRow: newBinding]) { _, new in new }))
        XCTAssertThrowsError(try fixture.service.previewUndo(receipt, for: fixture.profile))
    }

    func testDeletesAndRestoresSidebarOrderWithoutBinding() throws {
        let fixture = try Fixture()
        try fixture.set(Fixture.bindingRow, "{}")
        let before = try fixture.settings()
        let scan = try fixture.service.scan(fixture.profile, projectID: "project-a")
        let candidate = try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first })
        XCTAssertEqual(candidate.orders.count, 2)
        XCTAssertTrue(candidate.bindings.isEmpty)
        XCTAssertTrue(candidate.removesOnlyOrders)

        let result = try fixture.service.repair(fixture.preview([Fixture.first]))
        XCTAssertEqual(result.orderCount, 2)
        XCTAssertEqual(result.bindingCount, 0)
        let after = try fixture.settings()
        XCTAssertEqual(Set(after.keys.filter { after[$0] != before[$0] }), [Snapshot.currentOrders])
        XCTAssertTrue(identicalSettings(try Database(result.backup).settings(), before))
        let remaining = try fixture.service.scan(fixture.profile, projectID: "project-a").candidates
        XCTAssertFalse(remaining.contains { $0.id == Fixture.first })
        XCTAssertTrue(remaining.contains { $0.id == Fixture.normal && $0.hasLocalConversation })
        XCTAssertTrue(remaining.contains { $0.id == Fixture.second && $0.removesOnlyOrders })

        let receipt = try XCTUnwrap(result.receipt)
        try fixture.set(Snapshot.currentOrders, XCTUnwrap(before[Snapshot.currentOrders]))
        XCTAssertThrowsError(try fixture.service.previewUndo(receipt, for: fixture.profile))
        try fixture.set(Snapshot.currentOrders, XCTUnwrap(after[Snapshot.currentOrders]))

        let undo = try fixture.service.previewUndo(receipt, for: fixture.profile)
        XCTAssertEqual(undo.bindingCount, 0)
        _ = try fixture.service.undo(undo)
        XCTAssertEqual(try Snapshot(settings: fixture.settings()).orders().map(\.values),
                       try Snapshot(settings: before).orders().map(\.values))
        XCTAssertEqual(try fixture.settings()[Fixture.bindingRow], "{}")
    }

    func testMixedBatchKeepsUnrelatedRowsAndRecordsExactUndo() throws {
        let fixture = try Fixture()
        let bindings = "{\"local-chatgpt:fixture-local-a\":\"\(Fixture.first)\"}"
        try fixture.set(Fixture.bindingRow, bindings)
        let plan = try fixture.preview()
        XCTAssertEqual(plan.orderCount, 4)
        XCTAssertEqual(plan.bindingCount, 1)
        let result = try fixture.service.repair(plan)
        let after = try fixture.settings()
        XCTAssertEqual(after[Fixture.bindingRow], "{}")
        let receipt = try XCTUnwrap(result.receipt)
        let undo = try fixture.service.previewUndo(receipt, for: fixture.profile)
        XCTAssertEqual(undo.orderCount, 4)
        XCTAssertEqual(undo.bindingCount, 1)
        _ = try fixture.service.undo(undo)
        XCTAssertEqual(try Snapshot(settings: fixture.settings()).bindings().map(\.value), [Fixture.first])
    }

    func testLegacyOnlyAndRepeatedLocalOrderingCanBeRestored() throws {
        let fixture = try Fixture()
        let repeated = Fixture.legacy(Fixture.first)
        try fixture.set(Snapshot.currentOrders, """
            {"\(Fixture.legacyRange)":{"threadIds":["\(repeated)","\(Fixture.normal)","\(repeated)","\(Fixture.normal)"]}}
            """)
        try fixture.set(Fixture.bindingRow, "{}")
        let plan = try fixture.preview([Fixture.first])
        XCTAssertEqual(plan.orderCount, 2)
        let result = try fixture.service.repair(plan)
        let after = try fixture.settings()
        XCTAssertEqual(try Snapshot(settings: after).orders().first?.values, [Fixture.normal, Fixture.normal])
        let receipt = try XCTUnwrap(result.receipt)
        let undo = try fixture.service.previewUndo(receipt, for: fixture.profile)
        _ = try fixture.service.undo(undo)
        XCTAssertEqual(try Snapshot(settings: fixture.settings()).orders().first?.values,
                       [repeated, Fixture.normal, repeated, Fixture.normal])
    }

    func testProtectsLocalBindingAndMissingIndex() throws {
        let fixture = try Fixture()
        try Database(fixture.profile.state, .write).run("INSERT INTO threads VALUES (?)", ["fixture-local-a"])
        var scan = try fixture.service.scan(fixture.profile, projectID: "project-a")
        var first = try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first })
        XCTAssertEqual(first.state, .present)
        XCTAssertFalse(first.canRepair)
        XCTAssertThrowsError(try fixture.preview([Fixture.first]))

        try FileManager.default.removeItem(at: fixture.profile.catalog)
        scan = try fixture.service.scan(fixture.profile, projectID: "project-a")
        first = try XCTUnwrap(scan.candidates.first { $0.id == Fixture.second })
        guard case .unavailable = first.catalog else { return XCTFail("Expected missing catalog") }
        XCTAssertFalse(first.canRepair)
        XCTAssertThrowsError(try fixture.preview([Fixture.second]))
    }

    func testBrokenJSONAndDuplicateKeysStopScanButProjectsRemainAvailable() throws {
        let fixture = try Fixture()
        for value in ["{\"broken\": [}", #"{"same":{},"sa\u006de":{}}"#] {
            try fixture.set(Snapshot.currentOrders, value)
            XCTAssertEqual(try fixture.service.projects(in: fixture.profile).count, 2)
            XCTAssertThrowsError(try fixture.service.scan(fixture.profile, projectID: "project-a"))
            XCTAssertThrowsError(try fixture.preview())
        }
    }

    func testSharedOrderAndAmbiguousBindingsStayOutsideDeletion() throws {
        let fixture = try Fixture()
        let initial = try fixture.settings()
        let orders = try XCTUnwrap(initial[Snapshot.currentOrders])
        try fixture.set(Snapshot.currentOrders, orders.replacingOccurrences(of: Fixture.other, with: Fixture.first))
        var scan = try fixture.service.scan(fixture.profile, projectID: "project-a")
        XCTAssertTrue(try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first }).removesOnlyOrders)

        let db = try Database(fixture.profile.database, .write)
        let duplicate = Setting(scope: "electron-owner-atoms:other", key: Snapshot.bindingsKey)
        try db.run("INSERT INTO settings VALUES (?, ?, ?)", [
            duplicate.scope, duplicate.key, "{\"local-chatgpt:duplicate\":\"\(Fixture.first)\"}"
        ])
        scan = try fixture.service.scan(fixture.profile, projectID: "project-a")
        let first = try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first })
        XCTAssertEqual(first.bindings.count, 2)
        XCTAssertTrue(first.removesOnlyOrders)

        let before = try fixture.settings()
        let result = try fixture.service.repair(fixture.preview([Fixture.first]))
        let after = try fixture.settings()
        XCTAssertEqual(after[Fixture.bindingRow], before[Fixture.bindingRow])
        XCTAssertEqual(after[duplicate], before[duplicate])
        XCTAssertEqual(try Snapshot(settings: after).orders().first { $0.range == "chatgpt:project-ab" }?.values,
                       [Fixture.first])

        let receipt = try XCTUnwrap(result.receipt)
        _ = try fixture.service.undo(fixture.service.previewUndo(receipt, for: fixture.profile))
        let restored = try fixture.settings()
        XCTAssertEqual(restored[duplicate], before[duplicate])
        XCTAssertEqual(try Snapshot(settings: restored).orders().map(\.values),
                       try Snapshot(settings: before).orders().map(\.values))
    }

    func testAmbiguousLinkedRangeAloneCannotBeDeleted() throws {
        let fixture = try Fixture()
        try fixture.set(Snapshot.currentOrders, """
            {"linked:chatgpt:project-a:project-ab":{"threadIds":["\(Fixture.legacy(Fixture.first))"]}}
            """)
        let candidate = try XCTUnwrap(fixture.service.scan(fixture.profile, projectID: "project-a").candidates.first)
        XCTAssertEqual(candidate.id, Fixture.first)
        XCTAssertFalse(candidate.canRepair)
        XCTAssertThrowsError(try fixture.preview([Fixture.first]))
    }

    func testStalePreviewAndRunningChatGPTDoNotWrite() throws {
        let fixture = try Fixture()
        let plan = try fixture.preview()
        let before = try fixture.settings()
        fixture.running = true
        XCTAssertThrowsError(try fixture.service.repair(plan)) {
            XCTAssertTrue($0.localizedDescription.contains("完全退出"))
        }
        XCTAssertTrue(identicalSettings(try fixture.settings(), before))
        fixture.running = false
        try fixture.set(Snapshot.currentOrders, "\n" + XCTUnwrap(before[Snapshot.currentOrders]))
        let modified = try fixture.settings()
        XCTAssertThrowsError(try fixture.service.repair(plan)) {
            XCTAssertTrue($0.localizedDescription.contains("已变化"))
        }
        XCTAssertTrue(identicalSettings(try fixture.settings(), modified))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.backups.path), [])
    }

    func testLocalIndexChangeAfterPreviewPreventsWrite() throws {
        let fixture = try Fixture()
        let plan = try fixture.preview()
        let before = try fixture.settings()
        try Database(fixture.profile.catalog, .write).run("INSERT INTO local_thread_catalog VALUES (?)", [Fixture.first])
        XCTAssertThrowsError(try fixture.service.repair(plan))
        XCTAssertTrue(identicalSettings(try fixture.settings(), before))
    }

    func testSecondUpdateFailureRollsBackFirstUpdate() throws {
        let fixture = try Fixture(requireFirstOrder: true)
        let plan = try fixture.preview()
        let before = try fixture.settings()

        XCTAssertThrowsError(try fixture.service.repair(plan)) {
            XCTAssertTrue($0.localizedDescription.contains("CHECK constraint failed"))
        }
        XCTAssertTrue(identicalSettings(try fixture.settings(), before))
        let backups = try FileManager.default.contentsOfDirectory(at: fixture.backups, includingPropertiesForKeys: nil)
        XCTAssertEqual(backups.count, 1)
        let directory = try XCTUnwrap(backups.first)
        XCTAssertTrue(identicalSettings(
            try Database(directory.appendingPathComponent(fixture.profile.database.lastPathComponent)).settings(), before
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("undo.json").path))
    }

    func testUndoConflictsWithBindingReuseOrReorderedAnchors() throws {
        let fixture = try Fixture()
        let result = try fixture.service.repair(fixture.preview())
        let receipt = try XCTUnwrap(result.receipt)
        let after = try fixture.settings()
        let currentOrder = try XCTUnwrap(after[Snapshot.currentOrders])
        try fixture.set(Snapshot.currentOrders, currentOrder.replacingOccurrences(of: Fixture.normal, with: Fixture.added))
        XCTAssertThrowsError(try fixture.service.previewUndo(receipt, for: fixture.profile)) {
            XCTAssertTrue($0.localizedDescription.contains("无法确定恢复位置"))
        }
        try fixture.set(Snapshot.currentOrders, currentOrder)
        let undo = try fixture.service.previewUndo(receipt, for: fixture.profile)
        try fixture.set(Fixture.bindingRow, "{\"local-chatgpt:fixture-local-a\":\"\(Fixture.added)\"}")
        let conflict = try fixture.settings()
        XCTAssertThrowsError(try fixture.service.undo(undo)) {
            XCTAssertTrue($0.localizedDescription.contains("绑定键现在已有值"))
        }
        XCTAssertTrue(identicalSettings(try fixture.settings(), conflict))
    }

    func testWALBackupIncludesCommittedFramesAndCanBeOpenedAlone() throws {
        let fixture = try Fixture()
        let writer = try Database(fixture.profile.database, .write)
        XCTAssertEqual(try writer.query("PRAGMA journal_mode=WAL"), [["wal"]])
        XCTAssertEqual(try writer.query("PRAGMA wal_autocheckpoint=0"), [["0"]])
        let unrelated = Setting(scope: "global", key: "unrelated-2")
        try writer.update(unrelated, from: "initial 2", to: "in WAL")
        let plan = try fixture.preview([Fixture.second])
        let result = try fixture.service.repair(plan)
        withExtendedLifetime(writer) {}
        let standalone = fixture.directory.appendingPathComponent("standalone.sqlite")
        try FileManager.default.copyItem(at: result.backup, to: standalone)
        XCTAssertEqual(try Database(standalone).settings()[unrelated], "in WAL")
        XCTAssertEqual(try fixture.settings()[unrelated], "in WAL")
        let undo = try fixture.service.previewUndo(XCTUnwrap(result.receipt), for: fixture.profile)
        _ = try fixture.service.undo(undo)
    }

    func testExplicitLinksAndUnknownIDsNeverEnableWrite() throws {
        let fixture = try Fixture()
        XCTAssertEqual(ConversationID.parse(" https://chatgpt.com/g/project-a/c/\(Fixture.first.uppercased())?x=y "), Fixture.first)
        XCTAssertEqual(ConversationID.parse(Fixture.second), Fixture.second)
        XCTAssertNil(ConversationID.parse("https://example.com/c/\(Fixture.first)"))
        XCTAssertNil(ConversationID.parse("https://chatgpt.com/share/\(Fixture.first)"))
        let scan = try fixture.service.scan(fixture.profile, projectID: "project-a", requested: [Fixture.added])
        let candidate = try XCTUnwrap(scan.candidates.first { $0.id == Fixture.added })
        XCTAssertFalse(candidate.canRepair)
        XCTAssertTrue(candidate.orders.isEmpty)
        XCTAssertThrowsError(try fixture.preview([Fixture.added]))
    }

    func testCatalogTitleMatchesExactIDAndPreservesLocalProtection() throws {
        let fixture = try Fixture()
        let catalog = try Database(fixture.profile.catalog, .write)
        try catalog.run("ALTER TABLE local_thread_catalog ADD COLUMN display_title TEXT")
        try catalog.run("UPDATE local_thread_catalog SET display_title=? WHERE thread_id=?", [
            "  写作与沟通\n学习通作业  ", Fixture.normal
        ])
        try catalog.run("INSERT INTO local_thread_catalog VALUES (?,?)", [Fixture.first + "-extra", "不相关的标题"])
        try catalog.run("INSERT INTO local_thread_catalog VALUES (?,?)", ["fixture-local-b", "镜像对话标题"])

        let state = try Database(fixture.profile.state, .write)
        try state.run("ALTER TABLE threads ADD COLUMN title TEXT")
        try state.run("UPDATE threads SET title=? WHERE id=?", ["本地旧名称", Fixture.normal])
        try state.run("INSERT INTO threads VALUES (?,?)", [Fixture.added, "来自本地对话"])

        let scan = try fixture.service.scan(fixture.profile, projectID: "project-a", requested: [Fixture.added])
        let candidates = Dictionary(uniqueKeysWithValues: scan.candidates.map { ($0.id, $0) })
        XCTAssertEqual(candidates[Fixture.normal]?.title, CandidateTitle(text: "写作与沟通 学习通作业", source: .local))
        XCTAssertEqual(candidates[Fixture.added]?.title, CandidateTitle(text: "来自本地对话", source: .local))
        XCTAssertEqual(candidates[Fixture.normal]?.canRepair, false)
        XCTAssertNil(candidates[Fixture.first]?.title)
        XCTAssertEqual(candidates[Fixture.first]?.canRepair, true)
        XCTAssertNil(candidates[Fixture.second]?.title)
        XCTAssertEqual(candidates[Fixture.second]?.canRepair, false)

        try catalog.run("INSERT INTO local_thread_catalog VALUES (?,?)", [Fixture.normal, "冲突名称"])
        let conflicted = try fixture.service.scan(fixture.profile, projectID: "project-a")
        XCTAssertNil(conflicted.candidates.first { $0.id == Fixture.normal }?.title)
    }

    func testUnreadableHistoryLeavesPrimaryScanAvailable() throws {
        let fixture = try Fixture()
        let absent = fixture.directory.appendingPathComponent("missing.sqlite")
        let scan = try fixture.service.scan(fixture.profile, projectID: "project-a", comparison: absent)

        XCTAssertNotNil(scan.comparisonIssue)
        XCTAssertTrue(scan.comparison.isEmpty)
        XCTAssertTrue(try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first }).canRepair)
    }

    func testHistoryTitlesAppearInRepairAndUndoWithoutAffectingEligibility() throws {
        let fixture = try Fixture()
        let historical = try Fixture()
        let oldCatalog = historical.profile.catalog.deletingLastPathComponent().appendingPathComponent("codex-dev.db")
        let db = try Database(oldCatalog, .create)
        try db.run("CREATE TABLE local_thread_catalog (thread_id TEXT NOT NULL, display_title TEXT)")
        try db.run("INSERT INTO local_thread_catalog VALUES (?,?)", [Fixture.legacy(Fixture.first), "历史标题"])
        try db.run("INSERT INTO local_thread_catalog VALUES (?,?)", [Fixture.second, "   "])
        let title = CandidateTitle(text: "历史标题", source: .comparison)

        for source in [historical.profile.directory, oldCatalog] {
            let scan = try fixture.service.scan(fixture.profile, projectID: "project-a", comparison: source)
            let first = try XCTUnwrap(scan.candidates.first { $0.id == Fixture.first })
            XCTAssertEqual(first.title, title)
            XCTAssertTrue(first.canRepair)
            XCTAssertEqual(first.catalog, .absent)
            XCTAssertNil(scan.candidates.first { $0.id == Fixture.second }?.title)
        }

        let preview = try fixture.service.preview(fixture.profile, projectID: "project-a", ids: [Fixture.first], comparison: oldCatalog)
        XCTAssertEqual(preview.candidates.first?.title, title)
        let result = try fixture.service.repair(preview)
        XCTAssertEqual(result.conversationCount, 1)
        let receipt = try XCTUnwrap(result.receipt)
        XCTAssertEqual(try fixture.service.previewUndo(receipt, for: fixture.profile).candidates.first?.title, title)

        var oldReceipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
        oldReceipt.removeValue(forKey: "titles")
        oldReceipt.removeValue(forKey: "removals")
        oldReceipt["version"] = 1
        try JSONSerialization.data(withJSONObject: oldReceipt).write(to: receipt, options: .atomic)
        let legacyUndo = try fixture.service.previewUndo(receipt, for: fixture.profile)
        XCTAssertNil(legacyUndo.candidates.first?.title)
        XCTAssertEqual(try fixture.service.undo(legacyUndo).conversationCount, 1)
    }

    func testReplacedSourceFileInvalidatesPlan() throws {
        let fixture = try Fixture()
        let plan = try fixture.preview()
        let moved = fixture.directory.appendingPathComponent("moved.sqlite")
        try FileManager.default.moveItem(at: fixture.profile.database, to: moved)
        try FileManager.default.copyItem(at: moved, to: fixture.profile.database)
        XCTAssertThrowsError(try fixture.service.repair(plan)) {
            XCTAssertTrue($0.localizedDescription.contains("文件已更换"))
        }
    }
}

private final class Fixture {
    static let first = "10000000-0000-4000-8000-000000000001"
    static let second = "10000000-0000-4000-8000-000000000002"
    static let normal = "10000000-0000-4000-8000-000000000003"
    static let other = "10000000-0000-4000-8000-000000000004"
    static let added = "10000000-0000-4000-8000-000000000005"
    static let legacyRange = "linked:fixture:chatgpt:project-a"
    static let bindingRow = Setting(scope: "electron-owner-atoms:fixture", key: Snapshot.bindingsKey)

    static func legacy(_ id: String) -> String { ConversationID.legacyPrefix + id }

    let directory: URL
    let profile: Profile
    let backups: URL
    var running = false

    var service: RepairService { RepairService(backupDirectory: backups) { [weak self] in self?.running ?? true } }

    init(requireFirstOrder: Bool = false) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        profile = Profile(directory: directory.appendingPathComponent("profile", isDirectory: true))
        backups = directory.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: profile.catalog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)

        let db = try Database(profile.database, .create)
        let constraint = requireFirstOrder ? "CHECK (key <> '\(Snapshot.ordersKey)' OR instr(value, '\(Self.first)') > 0)" : ""
        try db.run("""
            CREATE TABLE settings (
              scope TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL \(constraint), PRIMARY KEY (scope,key)
            ) WITHOUT ROWID
            """)
        try db.run("INSERT INTO settings VALUES (?, ?, ?)", [
            "global", Snapshot.projectsKey,
            #"{"fixture-account":{"projects":[{"id":"project-a","name":"课程"},{"id":"project-ab","name":"课程"}]}}"#
        ])
        try db.run("INSERT INTO settings VALUES (?, ?, ?)", [
            Snapshot.currentOrders.scope, Snapshot.ordersKey,
            #"""
            {
                "chatgpt:project-a": {"threadIds":["\#(Self.first)","\#(Self.normal)","\#(Self.second)"], "tag": 1.25000e+05},
                "\#(Self.legacyRange)": {"threadIds":["\#(Self.legacy(Self.second))", "\#(Self.legacy(Self.first))"], "meta": {"label":"\u8bfe\u7a0b"}},
                "chatgpt:project-ab": {"threadIds":["\#(Self.other)"]}
            }
            """#
        ])
        try db.run("INSERT INTO settings VALUES (?, ?, ?)", [
            Self.bindingRow.scope, Self.bindingRow.key,
            """
            {"local-chatgpt:fixture-local-a": "\(Self.first)",
             "local-chatgpt:fixture-local-b": "\(Self.second)",
             "local-chatgpt:fixture-normal": "\(Self.normal)"}
            """
        ])
        try db.transaction(write: true) {
            for index in 0..<122 {
                try db.run("INSERT INTO settings VALUES (?, ?, ?)", ["global", "unrelated-\(index)", "initial \(index)"])
            }
        }
        let state = try Database(profile.state, .create)
        try state.run("CREATE TABLE threads (id TEXT NOT NULL PRIMARY KEY)")
        try state.run("INSERT INTO threads VALUES (?)", [Self.normal])
        let catalog = try Database(profile.catalog, .create)
        try catalog.run("CREATE TABLE local_thread_catalog (thread_id TEXT NOT NULL)")
        try catalog.run("INSERT INTO local_thread_catalog VALUES (?)", [Self.normal])
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func preview(_ ids: Set<String> = [Fixture.first, Fixture.second]) throws -> RepairPlan {
        try service.preview(profile, projectID: "project-a", ids: ids)
    }

    func settings() throws -> [Setting: String] { try Database(profile.database).settings() }

    func set(_ row: Setting, _ value: String) throws {
        let db = try Database(profile.database, .write)
        try db.run("UPDATE settings SET value=? WHERE scope=? AND key=?", [value, row.scope, row.key])
    }
}
