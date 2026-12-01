import SidebarRepairCore
import SwiftUI

struct CandidateRow: View {
    let candidate: Candidate
    @Binding var selected: Bool
    let comparison: String?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if candidate.canRepair {
                    Toggle(isOn: $selected) {
                        ConversationTitle(candidate: candidate)
                    }
                    .toggleStyle(.checkbox)
                } else {
                    Label {
                        ConversationTitle(candidate: candidate)
                    } icon: {
                        Image(systemName: "lock").foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 6)
                Text(candidate.canRepair ? "可删除" : candidate.hasLocalConversation ? "保留" : "无法删除")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .fixedSize()
                Button(expanded ? "收起" : "详情") { expanded.toggle() }
                    .font(.caption)
                    .buttonStyle(.borderless)
            }
            if let reason = candidate.reason ?? (candidate.removesOnlyOrders ? "只删除此项目里的侧栏记录。" : nil) {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 22)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if let source = candidate.title?.source {
                        Text(source == .comparison ? "标题来自历史副本" : "标题来自本地记录")
                    }
                    if let comparison { Text("历史副本 · \(comparison)") }
                    if !candidate.issues.isEmpty { Text(candidate.issues.joined(separator: " ")) }
                    Text("本地对话 · \(candidate.state.label)\n侧栏目录 · \(candidate.catalog.label)")
                    ReferenceList(candidate: candidate)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.leading, 22)
            }
        }
        .padding(.vertical, 10)
    }
}

struct ConversationTitle: View {
    let candidate: Candidate

    var body: some View {
        HStack(spacing: 7) {
            Text(candidate.title?.text ?? "标题未找到")
                .fontWeight(.medium)
                .lineLimit(2)
            if candidate.title == nil {
                Text("…\(candidate.id.suffix(8))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ReferenceList: View {
    let candidate: Candidate
    var showPlannedChanges = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("对话 ID  \(candidate.id)")
            ForEach(candidate.orders, id: \.self) { ref in
                Text("排序 · \(ref.scope) / \(ref.range)\n\(ref.value)")
            }
            ForEach(showPlannedChanges ? candidate.bindingsToRemove : candidate.bindings, id: \.self) { ref in
                Text("绑定 · \(ref.scope)\n\(ref.key) → \(ref.value)")
            }
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }
}
