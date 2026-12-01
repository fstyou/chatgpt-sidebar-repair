import AppKit
import SidebarRepairCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class RepairModel: ObservableObject {
    enum Preview: Identifiable {
        case repair(RepairPlan)
        case undo(UndoPlan)

        var id: String {
            switch self {
            case .repair: return "repair"
            case .undo: return "undo"
            }
        }
    }

    @Published var profile: Profile?
    @Published var projects: [Project] = []
    @Published var selectedProject: String?
    @Published var scan: Scan?
    @Published var selected: Set<String> = []
    @Published var search = ""
    @Published var comparison: URL?
    @Published var busy = false
    @Published var notice: Notice?
    @Published var preview: Preview?
    @Published var result: RepairResult?

    struct Notice {
        let message: String
        var detail: String? = nil
        var backup: URL? = nil
    }

    private var requested: Set<String> = []
    private var checkedDefaultProfile = false
    private let service = RepairService(
        backupDirectory: URL.applicationSupportDirectory
            .appendingPathComponent("ChatGPT Sidebar Repair/Backups", isDirectory: true),
        appIsRunning: {
            NSWorkspace.shared.runningApplications.contains { app in
                let id = app.bundleIdentifier?.lowercased() ?? ""
                return id == "com.openai.chat" || id == "com.openai.chatgpt" || id == "com.openai.codex"
                    || id.hasPrefix("com.openai.chat.") || id.hasPrefix("com.openai.chatgpt.") || id.hasPrefix("com.openai.codex.")
                    || ["ChatGPT", "Codex"].contains(app.localizedName ?? "")
            }
        }
    )

    func openDefaultProfile() {
        guard !checkedDefaultProfile else { return }
        checkedDefaultProfile = true
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard profile == nil, let defaultProfile = Profile.defaultProfile(in: home) else { return }
        openProfile(defaultProfile)
    }

    func chooseProfile() {
        guard let url = choose(
            title: "选择 ChatGPT 数据文件夹或副本",
            prompt: "打开", folders: true, files: false
        ) else { return }
        openProfile(Profile(directory: url))
    }

    private func openProfile(_ chosen: Profile) {
        profile = chosen
        projects = []
        selectedProject = nil
        scan = nil
        selected = []
        requested = []
        comparison = nil
        result = nil
        preview = nil
        search = ""
        let service = service
        run("无法打开这份数据。", { try service.projects(in: chosen) }) { [self] loaded in
            projects = loaded
            if loaded.count == 1 { chooseProject(loaded.first?.id) }
            if loaded.isEmpty { notice = Notice(message: "这份数据里没有找到项目。") }
        }
    }

    func chooseProject(_ id: String?) {
        guard selectedProject != id else { return }
        selectedProject = id
        requested = []
        selected = []
        search = ""
        rescan()
    }

    func rescan(keepSelection: Bool = false) {
        guard let profile, let selectedProject else {
            scan = nil
            return
        }
        let service = service
        let requested = requested
        let comparison = comparison
        if !keepSelection { selected = [] }
        scan = nil
        run("无法读取这个项目的对话。", {
            try service.scan(profile, projectID: selectedProject, requested: requested, comparison: comparison)
        }) { [self] value in
            scan = value
            selected.formIntersection(value.candidates.filter(\.canRepair).map(\.id))
            notice = value.comparisonIssue.map { Notice(message: "无法读取历史副本。", detail: $0) }
        }
    }

    func locateLink() {
        guard let id = ConversationID.parse(search), scan?.candidates.contains(where: { $0.id == id }) != true else {
            return
        }
        requested.insert(id)
        rescan(keepSelection: true)
    }

    func chooseComparison() {
        guard let url = choose(title: "选择历史副本的文件夹或数据库", prompt: "添加副本", folders: true) else {
            return
        }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path != profile?.database.path, resolved.path != profile?.directory.path else {
            notice = Notice(message: "请选择另一份数据作为历史副本。")
            return
        }
        comparison = resolved
        rescan()
    }

    func clearComparison() {
        comparison = nil
        rescan()
    }

    func prepareRepair() {
        guard let profile, let selectedProject else { return }
        let service = service
        let selected = selected
        let history = comparison
        run("无法预览删除。", { try service.preview(profile, projectID: selectedProject, ids: selected, comparison: history) }) { [self] in
            preview = .repair($0)
        }
    }

    func prepareUndo(_ receipt: URL? = nil) {
        guard let profile,
              let document = receipt ?? choose(title: "选择之前保存的撤销记录", prompt: "打开记录", types: [.json]) else { return }
        let service = service
        run("无法打开撤销记录。", {
            do {
                return try service.previewUndo(document, for: profile)
            } catch {
                throw RepairError(error.localizedDescription, backup: document.deletingLastPathComponent())
            }
        }) { [self] in
            preview = .undo($0)
        }
    }

    func commit(_ operation: Preview) {
        let service = service
        preview = nil
        let failure = operation.id == "undo" ? "撤销未完成。" : "删除未完成。"
        run(failure, {
            switch operation {
            case .repair(let plan): return try service.repair(plan)
            case .undo(let plan):
                do {
                    return try service.undo(plan)
                } catch {
                    let detail = error as? RepairError
                    throw RepairError(error.localizedDescription, userMessage: detail?.userMessage, backup: detail?.backup ?? plan.backup)
                }
            }
        }) { [self] in
            result = $0
            rescan()
        }
    }

    private func choose(
        title: String, prompt: String, folders: Bool = false, files: Bool = true, types: [UTType] = []
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = files
        panel.canChooseDirectories = folders
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = types
        panel.directoryURL = profile?.directory ?? FileManager.default.homeDirectoryForCurrentUser
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func run<T>(_ failure: String, _ work: @escaping () throws -> T, success: @escaping (T) -> Void) {
        busy = true
        notice = nil
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { Result(catching: work) }.value
            busy = false
            switch outcome {
            case .success(let value): success(value)
            case .failure(let error):
                let repairError = error as? RepairError
                notice = Notice(message: repairError?.userMessage ?? failure, detail: error.localizedDescription,
                                backup: repairError?.backup)
            }
        }
    }
}
