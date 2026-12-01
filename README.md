本项目全部由 ChatGPT 6.2 Sol + Codex 编写。

# ChatGPT macOS 侧栏修复

独立的 macOS 工具，用于清理 ChatGPT 桌面侧栏中打不开的项目条目。所有操作都在本机完成。工具修改的是本地侧栏记录，云端对话内容会保留。

## 使用

需要 macOS 13 或更新版本。GitHub Release 使用同时包含 Apple Silicon 和 Intel 架构的 ZIP。解压后打开应用。

1. 启动时自动以只读方式打开 `~/.codex`。找不到默认文件夹时，用「打开数据」手动选择。也可以用「更换数据」切换到副本。
2. 选择项目，搜索标题或粘贴对话链接。标题缺失时可从「详情」查看完整 ID，也可在「更多操作」中添加历史副本补查标题。
3. 勾选要从本地侧栏移除的条目，点击「预览删除」。展开「查看数据位置与具体改动」可核对目标。
4. 用 ⌘Q 退出 ChatGPT 和 Codex，再点击「备份并删除」。完成后重开 ChatGPT 检查侧栏。

「保留」表示工具找到了对应的本地对话。「无法删除」下方会显示原因。两份本地索引都找不到匹配，且能确认条目属于当前项目时，可以清理侧栏记录。只有侧栏排序记录的条目可能在同步后重现。

## 备份与撤销

备份保存在 `~/Library/Application Support/ChatGPT Sidebar Repair/Backups/`。从操作结果选择「预览撤销」即可恢复本次移除的记录。重开工具后，可在同一份数据上从「更多操作」打开备份旁的 `undo.json`。遇到冲突时，工具会停止并显示备份位置。

## 构建

需要支持 Swift 5.9 的 Xcode 工具链。应用使用 SwiftUI 和系统 SQLite。

```sh
Scripts/build-app.sh --test      # 在合成数据库上运行测试
Scripts/build-app.sh             # 生成当前架构的本地应用
Scripts/build-app.sh --release   # 生成通用版应用、ZIP 和 SHA-256 校验文件
```

`Sources/SidebarRepairApp` 包含界面，`Sources/SidebarRepairCore` 包含扫描、改动计划和 SQLite 事务。应用输出到 `build/`，发布附件输出到 `dist/`。


