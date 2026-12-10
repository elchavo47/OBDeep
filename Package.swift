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
                "CodingAccountViews.swift", "CodingModels.swift", "CodingBackups.swift", "CodingBackupsView.swift",
                "Dashboard.swift", "OBDeepApp.swift", "OnboardingView.swift", "VehicleEditor.swift", "Components.swift", "AdapterScreen.swift",
                "SettingsScreen.swift", "DiagnosticsScreen.swift", "CodingModuleViews.swift", "LeuchteEditor.swift", "ModuleBackup.swift",
                "IntegrityGuard.swift", "BrandLogo.swift", "ModuleNames.swift", "CodingStyle.swift",
                "Session.swift", "Session+Diagnostics.swift", "Session+Coding.swift",
                "VehicleCatalog.swift", "VehicleCatalog.json", "DTCCatalog.swift", "VAGFaults.json", "DTCPack.bin", "DTCPackKey.swift",
                "Assets.xcassets", "PrivacyInfo.xcprivacy",
                "en.lproj", "tr.lproj"
            ],
            sources: ["OBD.swift", "Garage.swift", "Catalog.swift", "ModuleTable.swift", "ECUEmulator.swift"]
        ),
        .testTarget(name: "OBDeepCoreTests", dependencies: ["OBDeepCore"], path: "Tests", exclude: ["Fixtures"])
    ]
)
