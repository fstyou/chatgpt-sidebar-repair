import SidebarRepairCore
import SwiftUI

struct RepairPreview: View {
    let operation: RepairModel.Preview
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var content: (Profile, Project, [Candidate], Int, Int) {
        switch operation {
        case .repair(let plan): return (plan.profile, plan.project, plan.candidates, plan.orderCount, plan.bindingCount)
        case .undo(let plan): return (plan.profile, plan.project, plan.candidates, plan.orderCount, plan.bindingCount)
        }
    }

    private var undo: Bool { operation.id == "undo" }

    var body: some View {
        let (profile, project, candidates, orderCount, bindingCount) = content
        VStack(alignment: .leading, spacing: 12) {
            Text(undo ? "确认撤销" : "确认删除侧栏记录").font(.title2.bold())
            Text("「\(project.name)」中的 \(candidates.count) 条对话").font(.headline)
            Text(undo ? "恢复这些对话的本地侧栏记录。" : "从本机侧栏移除所选条目。")
                .foregroundStyle(.secondary)
            if !undo, candidates.contains(where: \.removesOnlyOrders) {
                Text("只清理侧栏记录的条目可能在 ChatGPT 同步后重现。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text("请先用 ⌘Q 退出 ChatGPT 和 Codex。")
                .font(.callout)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(candidates) { candidate in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: "bubble").foregroundStyle(.secondary).accessibilityHidden(true)
                            ConversationTitle(candidate: candidate)
                        }
                    }
                    DisclosureGroup("查看数据位置与具体改动") {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(profile.database.path)
                            Text("项目 ID  \(project.id)")
                            Text("\(undo ? "恢复" : "移除") \(orderCount) 条排序记录和 \(bindingCount) 条绑定。")
                            ForEach(candidates) { candidate in
                                ReferenceList(candidate: candidate, showPlannedChanges: true)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.vertical, 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Label(profile.directory.lastPathComponent, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(profile.directory.path)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(undo ? "备份并撤销" : "备份并删除", action: confirm)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 620, height: 365)
    }
}
