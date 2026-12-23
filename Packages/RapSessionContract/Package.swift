// swift-tools-version: 6.0
import PackageDescription

// Rap's session contract, "rap-session/1": what a conversation looks like to a trusted device
// on the other end of the link (rap-link). Wire types only: Foundation, no AppKit, no
// dependency on the link, so Rap for Mac and a future Rap for iPhone can both use it.
// The link carries all of it as opaque bytes.
let package = Package(
    name: "RapSessionContract",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "RapSessionContract", targets: ["RapSessionContract"])],
    targets: [
        .target(name: "RapSessionContract"),
        .testTarget(name: "RapSessionContractTests", dependencies: ["RapSessionContract"]),
    ],
    swiftLanguageModes: [.v6]
)
