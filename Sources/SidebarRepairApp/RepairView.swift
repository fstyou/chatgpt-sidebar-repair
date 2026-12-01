import AppKit
import SidebarRepairCore
import SwiftUI

struct RepairView: View {
    @StateObject private var model = RepairModel()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                projects.frame(width: 200)
                Divider()
                workspace
            }
        }
        .task { model.openDefaultProfile() }
        .sheet(item: $model.preview) { operation in
            RepairPreview(operation: operation) { model.commit(operation) }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            if let profile = model.profile {
                Label(profile.directory.lastPathComponent, systemImage: "folder")
                    .lineLimit(1)
                    .help(profile.directory.path)
                if model.comparison != nil {
                    Text("已添加历史副本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.busy { ProgressView().controlSize(.small).accessibilityLabel("正在读取") }
            Button(model.profile == nil ? "打开数据…" : "更换数据…", action: model.chooseProfile)
            Menu {
                if let profile = model.profile {
                    Button("在 Finder 中查看数据") {
                        NSWorkspace.shared.activateFileViewerSelecting([profile.directory])
                    }
                    Button("打开撤销记录…") { model.prepareUndo() }
                    if model.selectedProject != nil {
                        Divider()
                        Button("添加历史副本…", action: model.chooseComparison)
                        if model.comparison != nil { Button("移除历史副本", action: model.clearComparison) }
                    }
                }
            } label: {
                Label("更多操作", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.profile == nil)
        }
        .disabled(model.busy)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var projects: some View {
        let repeatedNames = Set(Dictionary(grouping: model.projects, by: \.name).filter { $0.value.count > 1 }.keys)
        return VStack(alignment: .leading, spacing: 8) {
            Text("项目").font(.headline).padding(.horizontal, 12)
            List(selection: Binding(get: { model.selectedProject }, set: model.chooseProject)) {
                ForEach(Array(model.projects.enumerated()), id: \.offset) { _, project in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(project.name).lineLimit(1)
                        if repeatedNames.contains(project.name) {
                            Text(project.id)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .tag(project.id)
                    .help(project.id)
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.sidebar)
            .accessibilityLabel("项目列表")
        }
        .disabled(model.busy)
        .padding(.vertical, 14)
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let result = model.result { resultBanner(result) }
            if let notice = model.notice { noticeBanner(notice) }

            if let scan = model.scan {
                Text(scan.project.name).font(.title2.bold())
                controls
                candidateList(scan)
                Divider()
                HStack {
                    Text("已选 \(model.selected.count) 条对话").foregroundStyle(.secondary)
                    Spacer()
                    Button("预览删除…", action: model.prepareRepair)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selected.isEmpty || model.busy)
                }
            } else {
                welcome
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            if model.busy {
                Text("正在读取对话…").foregroundStyle(.secondary)
            } else if model.profile == nil {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("修复打不开的侧栏对话").font(.title2.bold())
                Text("打开 ChatGPT 数据的副本，查看可以修复的对话。")
                    .foregroundStyle(.secondary)
            } else if model.selectedProject == nil, !model.projects.isEmpty {
                Text("从左侧选择项目").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索标题或粘贴对话链接", text: $model.search)
                .onSubmit { if !model.busy { model.locateLink() } }
            if !model.search.isEmpty {
                Button {
                    model.search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
            if ConversationID.parse(model.search) != nil { Button("定位", action: model.locateLink) }
            Button {
                model.rescan()
            } label: {
                Label("重新扫描", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .help("重新扫描")
        }
        .disabled(model.busy)
    }

    private func candidateList(_ scan: Scan) -> some View {
        let filtered = visibleCandidates(scan.candidates)
        return VStack(alignment: .leading, spacing: 10) {
            if scan.candidates.contains(where: \.canRepair) {
                Text("勾选要从本地侧栏移除的条目。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if filtered.isEmpty {
                        Text(scan.candidates.isEmpty && model.search.isEmpty ? "这个项目里没有找到对话。" : "没有匹配的对话。")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 16)
                    }
                    ForEach(filtered) { candidate in
                        CandidateRow(candidate: candidate, selected: selection(for: candidate.id),
                                     comparison: scan.comparison[candidate.id])
                        Divider()
                    }
                }
            }
        }
    }

    private func visibleCandidates(_ candidates: [Candidate]) -> [Candidate] {
        let query = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = ConversationID.parse(query)
        let matches = candidates.filter { candidate in
            if let id { return candidate.id == id }
            return query.isEmpty || candidate.id.localizedCaseInsensitiveContains(query)
                || candidate.title?.text.localizedCaseInsensitiveContains(query) == true
        }
        return matches.filter(\.canRepair) + matches.filter { !$0.canRepair }
    }

    private func selection(for id: String) -> Binding<Bool> {
        Binding(get: { model.selected.contains(id) }, set: { isSelected in
            if isSelected { model.selected.insert(id) } else { model.selected.remove(id) }
        })
    }

    private func noticeBanner(_ notice: RepairModel.Notice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(notice.message, systemImage: "exclamationmark.circle")
            if let detail = notice.detail, detail != notice.message {
                DisclosureGroup("查看详情") {
                    Text(detail).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if let backup = notice.backup {
                Button("查看备份") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
            }
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func resultBanner(_ result: RepairResult) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            let action = result.receipt == nil ? "已恢复" : "已删除"
            Label("\(result.project.name) · \(action) \(result.conversationCount) 条对话的本地侧栏记录",
                  systemImage: "checkmark.circle")
                .font(.headline)
            Text("重新打开 ChatGPT 检查侧栏。").foregroundStyle(.secondary)
            HStack {
                Button("查看备份") { NSWorkspace.shared.activateFileViewerSelecting([result.backup]) }
                if let receipt = result.receipt {
                    Button("预览撤销…") { model.prepareUndo(receipt) }
                }
            }
            .controlSize(.small)
            .disabled(model.busy)
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }
}
