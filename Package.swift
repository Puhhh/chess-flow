// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Chess Flow",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ChessFlow", targets: ["ChessFlowApp"]),
               .library(name: "ChessDomain", targets: ["ChessDomain"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20")],
    targets: [
        .target(name: "ChessDomain"),
        .target(name: "ChessPersistence", dependencies: ["ChessDomain"]),
        .target(name: "ChessWorkbook", dependencies: ["ChessDomain", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .target(name: "ChessRules"),
        .target(name: "ChessGames", dependencies: ["ChessDomain", "ChessRules"]),
        .target(name: "ChessEngine", dependencies: ["ChessDomain", "ChessRules"]),
        .executableTarget(name: "ChessFlowApp", dependencies: ["ChessDomain", "ChessPersistence", "ChessWorkbook", "ChessGames", "ChessRules", "ChessEngine"]),
        .testTarget(name: "ChessDomainTests", dependencies: ["ChessDomain", "ChessPersistence"]),
        .testTarget(name: "ChessWorkbookTests", dependencies: ["ChessWorkbook", "ChessDomain", .product(name: "ZIPFoundation", package: "ZIPFoundation")]),
        .testTarget(name: "ChessRulesTests", dependencies: ["ChessRules"]),
        .testTarget(name: "ChessGamesTests", dependencies: ["ChessGames", "ChessDomain"]),
        .testTarget(name: "ChessEngineTests", dependencies: ["ChessEngine", "ChessDomain"]),
        .testTarget(name: "ChessFlowAppTests", dependencies: ["ChessFlowApp", "ChessDomain", "ChessGames", "ChessPersistence"])
    ]
)
