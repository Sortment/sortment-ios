// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Sortment",
    platforms: [.iOS(.v13), .macOS(.v12)],
    products: [
        .library(name: "Sortment", targets: ["Sortment"]),
        /// For the app's Notification Service Extension: images and action buttons.
        .library(name: "SortmentExtension", targets: ["SortmentExtension"]),
        /// For the app's Notification Content Extension: carousels.
        .library(name: "SortmentContentExtension", targets: ["SortmentContentExtension"]),
    ],
    targets: [
        .target(name: "Sortment", dependencies: ["SortmentExtension"], path: "Sources/Sortment"),
        .target(name: "SortmentExtension", path: "Sources/SortmentExtension"),
        .target(name: "SortmentContentExtension", dependencies: ["SortmentExtension"], path: "Sources/SortmentContentExtension"),
        .testTarget(name: "SortmentTests", dependencies: ["Sortment"], path: "Tests/SortmentTests"),
        .testTarget(name: "SortmentExtensionTests", dependencies: ["SortmentExtension"], path: "Tests/SortmentExtensionTests"),
    ],
    swiftLanguageVersions: [.v5]
)
