// swift-tools-version:6.0
// HMSDK: the hm-app contract client, built from hmkit/contract/spec.md.
//
// Contract source: contract/<minor>/PIN. A client pins the minor it was built
// against and treats a higher minor of the same major as compatible (spec §0). Moving the pin is
// a deliberate change: re-vendor contract/<x.y>/ and bump HMContract.pinned together.
import PackageDescription

let package = Package(
    name: "HMSDK",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "HMSDK", targets: ["HMSDK"])],
    targets: [
        .target(name: "HMSDK", resources: [.copy("Resources/hm-app.schema.json"), .copy("Resources/FamilyWebLayout")]),
        .testTarget(name: "HMSDKTests", dependencies: ["HMSDK"]),
    ]
)
