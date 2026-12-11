// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Build the runtime with scripts/build-core-ai-runtime.sh so the locked,
// patched checkout and its macOS 27.2 deployment target stay out of the editor graph.
let coreAIRuntimeBuild = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_RUNTIME_BUILD"] == "1"
let assembleCoreAIService = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_SERVICE_ASSEMBLY"] == "1"
let serviceProducts: [Product] = assembleCoreAIService ? [
    .executable(name: "HazakuraNextCoreAIService", targets: ["HazakuraNextCoreAIService"]),
] : []
let serviceTargets: [Target] = assembleCoreAIService ? [
    .executableTarget(name: "HazakuraNextCoreAIService", dependencies: ["HazakuraNextCore", "HazakuraNextAssist"]),
] : []
// Test-only executable; never part of the runtime lane or the default editor graph.
let sandboxProbeName = "HazakuraNextCoreAISandboxProbe"
let enableSandboxProbe = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_SANDBOX_PROBE"] == "1"
let sandboxProbeProducts: [Product] = enableSandboxProbe ? [
    .executable(name: sandboxProbeName, targets: [sandboxProbeName]),
] : []
let sandboxProbeTargets: [Target] = enableSandboxProbe ? [
    .executableTarget(name: sandboxProbeName, dependencies: ["HazakuraNextCore", "HazakuraNextAssist"]),
] : []
let directReleaseBuild = ProcessInfo.processInfo.environment["HAZAKURA_NEXT_DIRECT_RELEASE_BUILD"] == "1"
let assistTarget: Target = .target(name: "HazakuraNextAssist", dependencies: ["HazakuraNextCore"])
let assistUITarget: Target = .target(
    name: "HazakuraNextAssistUI", dependencies: ["HazakuraNextCore", "HazakuraNextEditor", "HazakuraNextAssist"]
)
let editorTargets: [Target] = [
    .target(name: "HazakuraNextCore"),
    .target(name: "HazakuraNextEditor", dependencies: ["HazakuraNextCore"]),
    .executableTarget(
        name: "HazakuraNext",
        dependencies: ["HazakuraNextCore", "HazakuraNextEditor"] + (directReleaseBuild ? [] : ["HazakuraNextAssist", "HazakuraNextAssistUI"]),
        swiftSettings: directReleaseBuild ? [.define("HAZAKURA_DIRECT_RELEASE")] : []
    ),
]
let package = directReleaseBuild ? Package(
    name: "HazakuraNextDirectRelease",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "HazakuraNext", targets: ["HazakuraNext"])],
    targets: editorTargets
) : coreAIRuntimeBuild ? Package(
    name: "HazakuraNextCoreAIRuntime",
    platforms: [.macOS("27.2")],
    products: [
        .library(name: "HazakuraNextCoreAIRuntime", targets: ["HazakuraNextCoreAIRuntime"]),
        .executable(name: "HazakuraNextCoreAIWorker", targets: ["HazakuraNextCoreAIWorker"]),
    ] + serviceProducts,
    dependencies: [
        .package(
            url: "https://github.com/john-rocky/coreai-kit",
            revision: "bebe09a050c144034c169af2074fda47fb7ba326"
        ),
    ],
    targets: [
        .target(name: "HazakuraNextCore"),
        assistTarget,
        .target(
            name: "HazakuraNextCoreAIRuntime",
            dependencies: ["HazakuraNextCore", "HazakuraNextAssist", .product(name: "CoreAIKit", package: "coreai-kit")]
        ),
        .executableTarget(name: "HazakuraNextCoreAIWorker", dependencies: ["HazakuraNextCore", "HazakuraNextAssist", "HazakuraNextCoreAIRuntime"]),
        .testTarget(
            name: "HazakuraNextCoreAIRuntimeTests",
            dependencies: [
                "HazakuraNextCoreAIRuntime",
                "HazakuraNextCore",
                "HazakuraNextAssist",
                .product(name: "CoreAIKit", package: "coreai-kit"),
            ]
        ),
    ] + serviceTargets
) : Package(
    name: "HazakuraNext",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "HazakuraNext", targets: ["HazakuraNext"]),
        .executable(name: "HazakuraNextModelProbe", targets: ["HazakuraNextModelProbe"]),
        .executable(name: "HazakuraNextLayoutProbe", targets: ["HazakuraNextLayoutProbe"]),
        .executable(name: "HazakuraNextCoreAIProbeHost", targets: ["HazakuraNextCoreAIProbeHost"]),
        .executable(name: "HazakuraNextCoreAIProbeService", targets: ["HazakuraNextCoreAIProbeService"]),
    ] + sandboxProbeProducts,
    targets: editorTargets + [assistTarget, assistUITarget,
        .executableTarget(name: "HazakuraNextModelProbe"),
        .executableTarget(name: "HazakuraNextLayoutProbe", dependencies: ["HazakuraNextCore", "HazakuraNextEditor"]),
        .executableTarget(name: "HazakuraNextCoreAIProbeHost", dependencies: ["HazakuraNextCore", "HazakuraNextAssist"]),
        .executableTarget(name: "HazakuraNextCoreAIProbeService", dependencies: ["HazakuraNextCore", "HazakuraNextAssist"]),
        .testTarget(name: "HazakuraNextLayoutProbeTests", dependencies: ["HazakuraNextLayoutProbe"]),
        .testTarget(name: "HazakuraNextModelProbeTests", dependencies: ["HazakuraNextModelProbe"]),
        .testTarget(
            name: "HazakuraNextCoreTests", dependencies: ["HazakuraNextCore", "HazakuraNextAssist"],
            resources: [.copy("Fixtures/Gemma4E4BV2Descriptor.json")]
        ),
        .testTarget(name: "HazakuraNextEditorTests", dependencies: ["HazakuraNextEditor"]),
        .testTarget(name: "HazakuraNextTests", dependencies: ["HazakuraNext", "HazakuraNextCore", "HazakuraNextAssist", "HazakuraNextAssistUI"]),
    ] + sandboxProbeTargets
)
