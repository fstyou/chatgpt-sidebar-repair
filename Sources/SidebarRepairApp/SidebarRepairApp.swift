import SwiftUI

@main
struct SidebarRepairApp: App {
    var body: some Scene {
        WindowGroup("ChatGPT 侧栏修复") {
            RepairView()
                .frame(minWidth: 800, minHeight: 560)
        }
        .defaultSize(width: 1040, height: 720)
    }
}
