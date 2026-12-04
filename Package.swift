// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "OBDeepCore",
    products: [.library(name: "OBDeepCore", targets: ["OBDeepCore"])],
    targets: [
        .target(
            name: "OBDeepCore",
            path: "iOS/App",
            exclude: [
                "AccessoryLink.swift", "Adapter.swift", "CodingAPI.swift", "CodingEnvelope.swift",
                "Dashboard.swift", "Garage.swift", "OBDeepApp.swift", "Screens.swift", "Session.swift",
                "VehicleCatalog.swift", "VINLookup.swift", "Assets.xcassets", "PrivacyInfo.xcprivacy",
                "en.lproj", "tr.lproj"
            ],
            sources: ["OBD.swift"]
        ),
        .testTarget(name: "OBDeepCoreTests", dependencies: ["OBDeepCore"], path: "Tests")
    ]
)
