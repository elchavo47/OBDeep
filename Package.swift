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
                "AccessoryLink.swift", "Adapter.swift", "CodingAPI.swift", "CodingEnvelope.swift", "CodingScreen.swift",
                "Dashboard.swift", "OBDeepApp.swift", "Screens.swift", "VehicleEditor.swift", "Session.swift",
                "VehicleCatalog.swift", "VehicleCatalog.json", "Assets.xcassets", "PrivacyInfo.xcprivacy",
                "en.lproj", "tr.lproj"
            ],
            sources: ["OBD.swift", "Garage.swift", "Catalog.swift", "ModuleTable.swift"]
        ),
        .testTarget(name: "OBDeepCoreTests", dependencies: ["OBDeepCore"], path: "Tests", exclude: ["Fixtures"])
    ]
)
