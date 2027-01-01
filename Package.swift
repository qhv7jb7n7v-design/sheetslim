// swift-tools-version: 6.0
import PackageDescription

var products: [Product] = [
    .library(name: "XLPackage", targets: ["XLPackage"]),
    .library(name: "XLCore", targets: ["XLCore"]),
    .library(name: "XLModules", targets: ["XLModules"]),
    .library(name: "XLReport", targets: ["XLReport"]),
    .executable(name: "xlopt", targets: ["xlopt"]),
    .executable(name: "xlcore", targets: ["PaneCore"]),
]

// Tests that compare with the inflate and the XML of the Foundation of macOS, on purpose: not the code under test.
#if os(macOS)
    let macOSOnlyTests: [String] = []
#else
    let macOSOnlyTests = ["RangeMutationTests.swift", "RepairBytesTests.swift"]
#endif

// ADR-0017: libxml2 and zlib of the system on macOS and Linux, our own copies where it has none. `#if os` is the system
// that builds, so a build for WebAssembly sets the variable; on macOS and Linux it is for the tests of these copies.
#if os(Windows)
    let vendoredLibs = true
#else
    let vendoredLibs = Context.environment["XLOPT_VENDORED_LIBS"] == "1"
#endif

let xml: Target =
    vendoredLibs
    ? .target(
        name: "CXML", path: "Sources/CXMLVendored", exclude: ["Copyright", "VERSION", "src/codegen"], sources: ["src"],
        publicHeadersPath: "include",
        cSettings: [
            .define("LIBXML_STATIC"), .headerSearchPath("config"), .headerSearchPath("src"),
            .headerSearchPath("src/include"),
        ],
        linkerSettings: [.linkedLibrary("bcrypt", .when(platforms: [.windows]))])
    : .systemLibrary(name: "CXML", pkgConfig: "libxml-2.0", providers: [.apt(["libxml2-dev"])])

let zlib: Target =
    vendoredLibs
    ? .target(
        name: "CZlib", path: "Sources/CZlibVendored", exclude: ["LICENSE", "VERSION"], sources: ["src"],
        publicHeadersPath: "include")
    : .systemLibrary(name: "CZlib", pkgConfig: "zlib", providers: [.apt(["zlib1g-dev"])])

var targets: [Target] = [
    xml,
    zlib,
    // vendored libdeflate (ADR-0002, design 2.2 §3.2): compressor only, no unsafeFlags
    .target(
        name: "CLibdeflate", exclude: ["COPYING", "VERSION"], sources: ["lib"],
        publicHeadersPath: "include", cSettings: [.define("NDEBUG")]),
    .target(name: "XLPackage", dependencies: ["CXML", "CZlib", "CLibdeflate"]),
    .target(
        name: "XLCore",
        dependencies: ["XLPackage", .product(name: "Crypto", package: "swift-crypto")]
    ),
    .testTarget(
        name: "XLPackageTests",
        dependencies: ["XLPackage", "CXML", "CZlib", .product(name: "Crypto", package: "swift-crypto")]),
    // design 1.4, 5.6: public API only, run in release with XLOPT_BENCH_FILE and XLOPT_BENCH_PART
    .testTarget(name: "XLPackageBenchmarks", dependencies: ["XLPackage"]),
    .testTarget(
        name: "XLCoreTests",
        dependencies: ["XLCore", "CXML", .product(name: "Crypto", package: "swift-crypto")]
    ),
    .target(
        name: "XLModules",
        dependencies: ["XLCore", "XLPackage", .product(name: "Crypto", package: "swift-crypto")]
    ),
    // texts and Markdown, shared by the CLI and the app (design 1.5 §1)
    .target(name: "XLReport", dependencies: ["XLCore", "XLModules"]),
    .executableTarget(
        name: "xlopt",
        dependencies: ["XLCore", "XLModules", "XLReport", .product(name: "Crypto", package: "swift-crypto")]),
    // the core as a program for the pane in Excel, built for WebAssembly as `xlcore` (design 9.1, section 3). A target
    // of that name would share its folder and its module with XLCore on a disk that does not tell the case of letters.
    .executableTarget(
        name: "PaneCore",
        dependencies: [
            "XLCore", "XLModules", "XLPackage", "XLReport", .product(name: "Crypto", package: "swift-crypto"),
        ]),
    .testTarget(
        name: "XLModulesTests",
        dependencies: ["XLModules", "XLReport", .product(name: "Crypto", package: "swift-crypto")],
        exclude: macOSOnlyTests),
    // design 1.6, 6: public API only, run in release with XLOPT_BENCH_FILE
    .testTarget(name: "XLModulesBenchmarks", dependencies: ["XLModules"]),
    .testTarget(
        name: "XLReportTests", dependencies: ["XLReport", .product(name: "Crypto", package: "swift-crypto")]),
    .testTarget(name: "XLoptTests", dependencies: ["xlopt", "XLReport"]),
    // design 9.1, section 2: the texts of the core in WebAssembly against a table of Foundation, for CI
    .executableTarget(name: "wasmtext", dependencies: ["XLCore", "XLPackage"], path: "Tests/WasmText"),
]

// ADR-0004: everything but the app builds on macOS and Linux.
#if os(macOS)
    products += [.library(name: "XLApp", targets: ["XLApp"])]
    targets += [
        // screens and view models of the app; the bundle itself is App/ (design 1.7 §1)
        .target(name: "XLApp", dependencies: ["XLCore", "XLModules", "XLReport"]),
        .testTarget(
            name: "XLAppTests",
            dependencies: [
                "XLApp", "XLCore", "XLModules", "XLReport", .product(name: "Crypto", package: "swift-crypto"),
                // the export of the app is compared with what `xlopt analyze` writes
                "xlopt",
            ]),
    ]
#endif

// The probe of Windows (docs/plans/windows, cards 04-06) reads and writes nothing: the two suites of what is ported,
// without the tests of writing, which do not compile there.
#if os(Windows)
    let windowsTests = ["XLPackageTests", "XLCoreTests"]
    targets.removeAll {
        ($0.type == .test && !windowsTests.contains($0.name)) || ["PaneCore", "wasmtext"].contains($0.name)
    }
    products.removeAll { $0.name == "xlcore" }
    targets.first { $0.name == "XLPackageTests" }?.exclude = ["FileCommitTests.swift", "FileProtectionTests.swift"]
#endif

let package = Package(
    name: "sheetslim",
    platforms: [.macOS(.v15)],
    products: products,
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.2.0")
    ],
    targets: targets,
    swiftLanguageModes: [.v6]
)
