// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "ChatGPTSidebarRepair",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "ChatGPTSidebarRepair", targets: ["SidebarRepairApp"])],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "SidebarRepairCore", dependencies: ["CSQLite"]),
        .executableTarget(name: "SidebarRepairApp", dependencies: ["SidebarRepairCore"]),
        .testTarget(name: "SidebarRepairCoreTests", dependencies: ["SidebarRepairCore", "CSQLite"])
    ]
)
