// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "TetsuIsland", platforms: [.macOS("14.6")], products: [.executable(name: "TetsuIsland", targets: ["TetsuIsland"])], targets: [.executableTarget(name: "TetsuIsland"), .testTarget(name: "TetsuIslandTests", dependencies: ["TetsuIsland"])])
