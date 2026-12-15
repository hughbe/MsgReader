// swift-tools-version:5.3
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "MsgReader",
    products: [
        // Products define the executables and libraries produced by a package, and make them visible to other packages.
        .library(
            name: "MsgReader",
            targets: ["MsgReader"]),
    ],
    dependencies: [
        // Dependencies declare other packages that this package depends on.
        .package(path: "../CodePages"),
        .package(url: "https://github.com/hughbe/CompoundFileReader", from: "2.1.0"),
        .package(url: "https://github.com/hughbe/CompressedRtf", from: "1.3.1"),
        .package(url: "https://github.com/hughbe/DataStream", from: "2.1.3"),
        .package(url: "https://github.com/hughbe/MimeReader", from: "1.2.1"),
        .package(name: "MAPI", url: "https://github.com/hughbe/SwiftMAPI", from: "2.5.1"),
        .package(url: "https://github.com/hughbe/WindowsDataTypes", from: "1.2.0"),
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages which this package depends on.
        .target(
            name: "MsgReader",
            dependencies: ["CodePages", "CompoundFileReader", "CompressedRtf", "DataStream", "MAPI", "MimeReader", "WindowsDataTypes"]),
        .testTarget(
            name: "MsgReaderTests",
            dependencies: ["MsgReader", "CompoundFileReader", "CompressedRtf", "MAPI", "MimeReader", .product(name: "MAPITestSupport", package: "MAPI"), "WindowsDataTypes"],
            resources: [.process("Resources")]),
    ]
)
