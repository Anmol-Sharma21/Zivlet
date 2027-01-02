// swift-tools-version: 6.2
import PackageDescription

// Swift 6 language mode + these upcoming features; warnings are errors.
let strict: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .treatAllWarnings(as: .error),
]
// AppKit/SwiftUI shell modules: main-actor by default (SE-0466).
let shell: [SwiftSetting] = strict + [.defaultIsolation(MainActor.self)]
// qpdf's headers, which only the CZivletPDF shim includes (no module map: Swift never imports qpdf).
let qpdfHeaders = Context.packageDirectory + "/../../Vendor/out/CQPDF.xcframework/macos-arm64/Headers/CQPDF"

let package = Package(
    name: "ZivletKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(
            name: "ZivletKit",
            targets: [
                "ZivletCore", "ZivletTrigger", "ZivletWheelCore", "ZivletEngineKit", "EngineMedia", "EngineImage",
                "ZivletRuntime", "ZivletTriggerHost", "ZivletWheel", "ZivletActions", "ZivletSettings", "ZivletUI",
                "ZivletNotchCore", "ZivletNotch", "ZivletShelfCore", "ZivletBox", "ZivletIPC",
                "ZivletWorkerCore", "EngineVision", "ZivletFinderMenu",
            ]),
        // What ZivletFinder.appex links: the menu, the new-item maker and the requests it leaves for the app.
        .library(name: "ZivletFinderKit", targets: ["ZivletFinderMenu"]),
        // What ZivletWorker.xpc links: the image and PDF engines and the worker's service, nothing of the app
        // shell. EnginePDF (qpdf) and EngineArchive (libarchive) are linked only here, never into the app.
        .library(
            name: "ZivletWorkerKit",
            targets: [
                "ZivletCore", "ZivletEngineKit", "EngineImage", "EngineVision", "EnginePDF",
                "EngineOfficeCrypto", "EngineArchive", "ZivletIPC", "ZivletWorkerCore",
            ]),
        // What ZivletGrants.xpc links: the read-only grants and the peer rule.
        .library(name: "ZivletGrantsKit", targets: ["ZivletGrantsCore", "ZivletIPC"]),
        // What the `zivlet` command-line tool links: the app's runtime and its own commands, nothing of the app shell.
        .library(name: "ZivletCLIKit", targets: ["ZivletCLIKit"]),
    ],
    targets: [
        .target(name: "ZivletCore", swiftSettings: strict),
        .target(name: "ZivletTrigger", dependencies: ["ZivletCore"], swiftSettings: strict),
        .target(name: "ZivletWheelCore", dependencies: ["ZivletCore"], swiftSettings: strict),
        .target(name: "ZivletTriggerHost", dependencies: ["ZivletTrigger"], swiftSettings: shell),
        .target(name: "ZivletWheel", dependencies: ["ZivletWheelCore", "ZivletTrigger"], swiftSettings: shell),
        // The notch island: pure geometry, layout, machine, arbiter; the AppKit panel and hosts.
        .target(name: "ZivletNotchCore", dependencies: ["ZivletCore"], swiftSettings: strict),
        .target(name: "ZivletNotch", dependencies: ["ZivletNotchCore"], swiftSettings: shell),
        // The Drop Box's data: boxes, items, bookmarks, the store and plans; Foundation only.
        .target(name: "ZivletShelfCore", dependencies: ["ZivletCore"], swiftSettings: strict),
        // Finder's right-click menu: what it offers, new files and folders, and the requests the extension leaves for
        // the app. Foundation only; the extension and the app both link it.
        .target(name: "ZivletFinderMenu", dependencies: ["ZivletCore", "ZivletWheelCore"], swiftSettings: strict),
        .target(name: "ZivletEngineKit", dependencies: ["ZivletCore"], swiftSettings: strict),
        .target(name: "EngineMedia", dependencies: ["ZivletEngineKit"], swiftSettings: strict),
        // Office encryption: our own compound file and Agile code on CommonCrypto, worker only.
        .target(name: "EngineOfficeCrypto", dependencies: ["ZivletCore", "ZivletEngineKit"], swiftSettings: strict),
        // The worker's messages, their protocol version, request validation and the peer rule.
        .target(
            name: "ZivletIPC", dependencies: ["ZivletCore", "ZivletEngineKit", "EngineVision"], swiftSettings: strict),
        // The worker's service without XPC: validation, engines, cancel and the idle exit.
        .target(
            name: "ZivletWorkerCore", dependencies: ["ZivletIPC", "ZivletCore", "ZivletEngineKit", "EngineVision"],
            swiftSettings: strict),
        // The helper that makes read-only grants for the sandboxed worker.
        .target(name: "ZivletGrantsCore", dependencies: ["ZivletIPC"], swiftSettings: strict),
        // Built by Vendor/ensure-native.sh before every make target that reads this manifest.
        .binaryTarget(name: "CWebP", path: "../../Vendor/out/CWebP.xcframework"),
        .binaryTarget(name: "CZivletSVG", path: "../../Vendor/out/CZivletSVG.xcframework"),
        .target(name: "EngineImage", dependencies: ["ZivletEngineKit", "CWebP", "CZivletSVG"], swiftSettings: strict),
        // qpdf 12 with libjpeg-turbo, static, native crypto only; Vendor/ensure-native.sh builds it.
        .binaryTarget(name: "CQPDF", path: "../../Vendor/out/CQPDF.xcframework"),
        // Our own C++ shim with a C header around qpdf, so Swift needs no C++ interop.
        .target(
            name: "CZivletPDF", dependencies: ["CQPDF"],
            cxxSettings: [.unsafeFlags(["-I", qpdfHeaders])],
            linkerSettings: [.linkedLibrary("c++"), .linkedLibrary("z")]),
        // PDF structure, passwords and encryption through the shim; hosted only by the worker.
        .target(
            name: "EnginePDF", dependencies: ["CZivletPDF", "EngineVision", "ZivletCore", "ZivletEngineKit"],
            swiftSettings: strict),
        // libarchive 3.8 with Zivlet's NFC patch, xz, zstd and lz4, static; built by Vendor/build-archive.sh.
        .binaryTarget(name: "CArchive", path: "../../Vendor/out/CArchive.xcframework"),
        // Archives: conversions and ZIP passwords; hosted only by the worker.
        .target(
            name: "EngineArchive", dependencies: ["CArchive", "ZivletCore", "ZivletEngineKit"], swiftSettings: strict),
        // Vision text recognition and PDF text for Copy Text; its calls run only in the worker.
        .target(name: "EngineVision", dependencies: ["ZivletCore", "ZivletEngineKit"], swiftSettings: strict),
        .target(
            name: "ZivletRuntime",
            dependencies: ["ZivletEngineKit", "EngineMedia", "EngineImage", "ZivletIPC", "EngineVision"],
            swiftSettings: strict),
        // Copy, Copy Path, AirDrop, Move, Terminal: AppKit side effects behind small ports.
        .target(name: "ZivletActions", dependencies: ["ZivletCore", "ZivletRuntime"], swiftSettings: shell),
        // The Drop Box's panel, views, intake and controller, and the notch tray that drives it.
        .target(
            name: "ZivletBox",
            dependencies: [
                "ZivletCore", "ZivletShelfCore", "ZivletActions", "ZivletRuntime", "ZivletNotchCore", "ZivletNotch",
                "ZivletTrigger",
            ], swiftSettings: shell),
        // Versioned, validated settings values and their UserDefaults store; no AppKit.
        .target(name: "ZivletSettings", dependencies: ["ZivletTrigger", "ZivletCore"], swiftSettings: strict),
        // The app shell's windows and panels: Settings, the status menu model, onboarding, the HUD.
        .target(
            name: "ZivletUI",
            dependencies: [
                "ZivletCore", "ZivletTrigger", "ZivletWheelCore", "ZivletEngineKit", "ZivletRuntime", "ZivletActions",
                "ZivletSettings", "ZivletNotchCore", "ZivletNotch", "EngineVision",
            ], swiftSettings: shell),
        // The `zivlet` command-line tool: its arguments, its output and its commands on the app's runtime.
        .target(
            name: "ZivletCLIKit",
            dependencies: [
                "ZivletCore", "ZivletEngineKit", "ZivletRuntime", "ZivletSettings", "EngineMedia", "EngineVision",
                "ZivletIPC",
            ], swiftSettings: strict),
        // Writes the image fixtures for Fixtures/generate.sh; a dev tool, not shipped or gated.
        .executableTarget(name: "zivlet-fixtures", dependencies: ["CWebP", "DNGFixture"], swiftSettings: strict),
        // Times one engine conversion; a dev tool, not shipped or gated.
        .executableTarget(
            name: "zivlet-bench", dependencies: ["ZivletCore", "ZivletEngineKit", "EngineImage", "EngineMedia"],
            swiftSettings: strict),
        // Scores and tunes the notch-proximity rule on drag traces; a dev tool, not shipped or gated.
        .executableTarget(
            name: "zivlet-traces", dependencies: ["ZivletTrigger", "ZivletCore", "ZivletNotchCore"],
            swiftSettings: strict),
        // Runs the qpdf smoke calls in a process of their own, for the test that expects no output; a
        // dev tool, not shipped or gated.
        .executableTarget(
            name: "zivlet-pdf-probe", dependencies: ["EnginePDF", "ZivletCore", "ZivletEngineKit"],
            swiftSettings: strict),
        // Replays files through the Office reader's fuzz target; a dev tool, not shipped or gated.
        .executableTarget(name: "zivlet-cfb-fuzz", dependencies: ["EngineOfficeCrypto"], swiftSettings: strict),
        // Makes, locks, unlocks and checks Office files for the smoke, the oracle and a person with Word; a dev tool,
        // not shipped or gated.
        .executableTarget(
            name: "zivlet-office-probe",
            dependencies: ["EngineOfficeCrypto", "OfficeTestSupport", "ZivletCore", "ZivletEngineKit"],
            swiftSettings: strict),
        .target(name: "TestSupport", path: "Tests/TestSupport", swiftSettings: strict),
        // Archives of every kind written at test time, good and hostile; never shipped.
        .target(
            name: "ArchiveTestSupport", dependencies: ["CArchive", "ZivletCore", "TestSupport"],
            path: "Tests/ArchiveTestSupport", swiftSettings: strict),
        // A loopback worker transport (JSON both ways, crashes on demand) for the connection and retry tests.
        .target(
            name: "WorkerTestSupport",
            dependencies: [
                "ZivletRuntime", "ZivletWorkerCore", "ZivletIPC", "ZivletEngineKit", "EngineVision", "TestSupport",
            ],
            path: "Tests/WorkerTestSupport", swiftSettings: strict),
        // A raw DNG from our own bytes, for the engine tests and the fixture set: ImageIO cannot write one.
        .target(name: "DNGFixture", path: "Tests/DNGFixture", swiftSettings: strict),
        .target(
            name: "EngineTestSupport", dependencies: ["ZivletEngineKit"], path: "Tests/EngineTestSupport",
            swiftSettings: strict),
        // The CER tool and the 12 Hindi + English OCR fixtures rendered at test time.
        .target(
            name: "OCRTestSupport", path: "Tests/OCRTestSupport", resources: [.copy("Resources/ocr-fixtures.json")],
            swiftSettings: strict),

        // Seeded synthetic drags and the recorded-trace reader for the shake and proximity tests.
        .target(
            name: "DragTraceSupport",
            dependencies: ["ZivletTrigger", "ZivletCore", "ZivletNotchCore", "TestSupport", "NotchTestSupport"],
            path: "Tests/DragTraceSupport", swiftSettings: strict),

        // Office packages and broken containers made at test time from our own text and bytes.
        .target(
            name: "OfficeTestSupport", dependencies: ["TestSupport"], path: "Tests/OfficeTestSupport",
            swiftSettings: strict),

        // Display fixtures, a fake display provider and a manual clock for the notch and HUD test bundles.
        .target(
            name: "NotchTestSupport", dependencies: ["ZivletNotch", "ZivletNotchCore", "ZivletCore"],
            path: "Tests/NotchTestSupport", swiftSettings: strict),

        .testTarget(name: "ZivletCoreTests", dependencies: ["ZivletCore"], swiftSettings: strict),
        .testTarget(
            name: "ZivletIPCTests",
            dependencies: ["ZivletIPC", "ZivletCore", "ZivletEngineKit", "EngineVision", "TestSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletGrantsCoreTests", dependencies: ["ZivletGrantsCore", "ZivletIPC", "TestSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletWorkerCoreTests",
            dependencies: [
                "ZivletWorkerCore", "ZivletIPC", "ZivletCore", "ZivletEngineKit", "EngineVision", "EngineTestSupport",
                "TestSupport", "OCRTestSupport", "WorkerTestSupport", "EnginePDF", "EngineImage", "ZivletRuntime",
                "EngineOfficeCrypto", "OfficeTestSupport",
                "EngineArchive", "ArchiveTestSupport",
            ],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletTriggerTests",
            dependencies: ["ZivletTrigger", "ZivletCore", "TestSupport", "DragTraceSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletTracesToolTests",
            dependencies: ["zivlet-traces", "ZivletTrigger", "TestSupport", "DragTraceSupport"], swiftSettings: strict),
        .testTarget(
            name: "ZivletWheelCoreTests", dependencies: ["ZivletWheelCore", "TestSupport"], swiftSettings: strict),
        .testTarget(
            name: "ZivletTriggerHostTests",
            dependencies: ["ZivletTriggerHost", "ZivletTrigger", "ZivletCore", "TestSupport"],
            swiftSettings: shell),
        .testTarget(
            name: "ZivletFinderMenuTests",
            dependencies: ["ZivletFinderMenu", "ZivletWheelCore", "ZivletCore", "TestSupport"], swiftSettings: strict),
        .testTarget(name: "ZivletWheelTests", dependencies: ["ZivletWheel"], swiftSettings: shell),
        .testTarget(
            name: "ZivletEngineKitTests", dependencies: ["ZivletEngineKit", "TestSupport", "EngineTestSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "EngineMediaTests", dependencies: ["EngineMedia", "TestSupport", "EngineTestSupport"],
            resources: [.copy("Goldens")],
            swiftSettings: strict),
        .testTarget(
            name: "EngineImageTests",
            dependencies: ["EngineImage", "EngineTestSupport", "CWebP", "CZivletSVG", "DNGFixture"],
            resources: [.copy("Goldens")], swiftSettings: strict),
        .testTarget(
            name: "EngineVisionTests",
            dependencies: [
                "EngineVision", "ZivletCore", "ZivletEngineKit", "OCRTestSupport", "DNGFixture", "TestSupport",
            ],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletRuntimeTests",
            dependencies: [
                "ZivletRuntime", "EngineTestSupport", "TestSupport", "WorkerTestSupport", "ZivletIPC",
                "ZivletWorkerCore", "ZivletGrantsCore",
                "EngineVision", "EngineOfficeCrypto", "OfficeTestSupport",
            ], swiftSettings: strict),
        .testTarget(
            name: "ZivletActionsTests", dependencies: ["ZivletActions", "TestSupport"], swiftSettings: shell),
        .testTarget(
            name: "ZivletSettingsTests", dependencies: ["ZivletSettings", "ZivletCore", "TestSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletUITests", dependencies: ["ZivletUI", "TestSupport", "NotchTestSupport", "EngineVision"],
            swiftSettings: shell),
        .testTarget(
            name: "ZivletNotchCoreTests", dependencies: ["ZivletNotchCore", "ZivletCore", "NotchTestSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletNotchTests",
            dependencies: ["ZivletNotch", "ZivletNotchCore", "ZivletCore", "NotchTestSupport"],
            swiftSettings: shell),
        .testTarget(
            name: "ZivletShelfCoreTests", dependencies: ["ZivletShelfCore", "ZivletCore", "TestSupport"],
            swiftSettings: strict),
        .testTarget(
            name: "ZivletBoxTests",
            dependencies: [
                "ZivletBox", "ZivletShelfCore", "ZivletActions", "ZivletRuntime", "ZivletTriggerHost", "ZivletCore",
                "ZivletNotch", "ZivletNotchCore", "ZivletTrigger", "TestSupport", "NotchTestSupport",
            ],
            swiftSettings: shell),
        .testTarget(
            name: "ZivletCLIKitTests",
            dependencies: [
                "ZivletCLIKit", "ZivletCore", "ZivletEngineKit", "ZivletRuntime", "ZivletIPC", "ZivletWorkerCore",
                "EngineImage", "EngineMedia", "EnginePDF", "EngineVision", "EngineOfficeCrypto", "ZivletSettings",
                "EngineArchive", "ArchiveTestSupport", "EngineTestSupport", "TestSupport", "WorkerTestSupport",
            ], swiftSettings: strict),
        // Real-time budgets: judged only by Scripts/timing.sh below the load limit, with ZIVLET_TIMING=1.
        .testTarget(
            name: "ZivletTimingTests",
            dependencies: [
                "ZivletUI", "ZivletNotch", "ZivletNotchCore", "ZivletCore", "ZivletRuntime", "ZivletEngineKit",
                "EngineMedia", "EnginePDF", "EngineArchive", "ArchiveTestSupport", "NotchTestSupport",
                "EngineTestSupport", "TestSupport", "EngineOfficeCrypto", "OfficeTestSupport", "ZivletTrigger",
            ],
            swiftSettings: strict),
        .testTarget(
            name: "EnginePDFTests",
            dependencies: [
                "EnginePDF", "EngineVision", "EngineTestSupport", "OCRTestSupport", "TestSupport", "ZivletCore",
                "ZivletEngineKit", "zivlet-pdf-probe",
            ],
            swiftSettings: strict),
        .testTarget(
            name: "EngineOfficeCryptoTests",
            dependencies: [
                "EngineOfficeCrypto", "OfficeTestSupport", "TestSupport", "ZivletCore", "ZivletEngineKit",
                "zivlet-office-probe",
            ],
            swiftSettings: strict),
        .testTarget(
            name: "EngineArchiveTests",
            dependencies: [
                "EngineArchive", "ArchiveTestSupport", "CArchive", "ZivletEngineKit", "ZivletCore", "TestSupport",
            ],
            swiftSettings: strict),
        // The 161-pair matrix through the real pipeline; conversions run only with ZIVLET_MATRIX=subset|full.
        .testTarget(
            name: "ZivletMatrixTests",
            dependencies: [
                "ZivletRuntime", "ZivletCore", "ZivletEngineKit", "EngineMedia", "EngineImage", "EnginePDF",
                "EngineTestSupport", "TestSupport",
            ],
            swiftSettings: strict),
    ],
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx20
)
