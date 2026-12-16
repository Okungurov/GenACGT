// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "GenACGT",
    platforms: [.macOS(.v26)],
    targets: [
        // Rules and data logic with no SwiftUI, so tests run without the app.
        .target(name: "GenACGTKit", dependencies: ["CLZMA", "CLibdeflate"]),
        // libdeflate 1.27 (MIT), the faster deflate that htslib uses inside samtools and bcftools: every BGZF block and every
        // whole buffer GenACGT inflates or packs itself goes through it too (5 December 2026). Plain one-stream gzip read as
        // it comes stays with zlib (libdeflate takes whole buffers only).
        .target(name: "CLibdeflate", exclude: ["COPYING", "README.md"],
                cSettings: [.headerSearchPath("include"), .unsafeFlags(["-O2", "-Wno-shorten-64-to-32"])]),
        // liblzma's multithreaded xz decoder, from the liblzma macOS ships: an index archive unpacks on every core.
        .target(name: "CLZMA", linkerSettings: [.linkedLibrary("lzma")]),
        // genacgt-bins (C): a BAM's records laid out in bins by position, each bin sorted whole in memory, the sorted bins
        // read in order into markdup (14 December 2026): no unsorted BAM and sort's parts on disk side by side. In the app
        // beside its executable.
        .executableTarget(name: "genacgt-bins", dependencies: ["CLibdeflate"],
                          cSettings: [.unsafeFlags(["-O2"])]),
        .executableTarget(
            name: "GenACGT",
            dependencies: ["GenACGTKit"],
            // App code runs on the main thread unless you say otherwise.
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "GenACGTKitTests", dependencies: ["GenACGTKit"], exclude: ["Fixtures"]),
    ]
)
