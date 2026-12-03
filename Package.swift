// swift-tools-version: 6.0
import PackageDescription

let cltFrameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltLibs = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"

let package = Package(
    name: "Stickmate",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "StickmateCore", targets: ["StickmateCore"]),
        .executable(name: "stickmate", targets: ["StickmateCLI"]),
    ],
    dependencies: [
        // SQLite database toolkit for the library.
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        // In-app updates.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Pure logic + SoundCloud + downloading + tagging. No UI.
        .target(name: "StickmateCore", dependencies: ["StickmateAnalysis", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: [.unsafeFlags(["-enable-testing"])], linkerSettings: [.linkedFramework("DiskArbitration")]),

        // BPM (qm-dsp) + key (libkeyfinder) behind a tiny C interface.
        .target(
            name: "CAnalysis",
            path: "Sources/CAnalysis",
            exclude: ["keyfinder/LICENSE", "qm-dsp/COPYING"],
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("qm-dsp"),
                .headerSearchPath("qm-dsp/ext/kissfft"),
                .headerSearchPath("qm-dsp/ext/kissfft/tools"),
                .define("kiss_fft_scalar", to: "double"),
                .unsafeFlags(["-O3", "-w"]),
            ],
            cxxSettings: [
                .headerSearchPath("."),
                .headerSearchPath("qm-dsp"),
                .headerSearchPath("qm-dsp/ext/kissfft"),
                .headerSearchPath("qm-dsp/ext/kissfft/tools"),
                .define("kiss_fft_scalar", to: "double"),
                .unsafeFlags(["-O3", "-w"]),
            ],
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        .target(name: "StickmateAnalysis", dependencies: ["CAnalysis"]),

        // The Mac app (SwiftUI). Packaged into Stickmate.app by scripts/make-app.sh.
        .executableTarget(
            name: "StickmateApp",
            dependencies: ["StickmateCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.linkedFramework("WebKit"), .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),

        // Command-line tool used for the Phase 0 spike and for debugging.
        .executableTarget(name: "StickmateCLI", dependencies: ["StickmateCore", "StickmateAnalysis"]),

        // Unit tests. Run with: swift run StickmateTests
        // (An executable instead of a test target, so it works with only the Command Line Tools — no Xcode.)
        .executableTarget(
            name: "StickmateTests",
            dependencies: ["StickmateCore"],
            path: "Tests/StickmateCoreTests",
            swiftSettings: [.unsafeFlags(["-F", cltFrameworks, "-enable-testing"])],
            linkerSettings: [.unsafeFlags(["-F", cltFrameworks, "-framework", "Testing",
                                           "-Xlinker", "-rpath", "-Xlinker", cltFrameworks,
                                           "-Xlinker", "-rpath", "-Xlinker", cltLibs])]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
