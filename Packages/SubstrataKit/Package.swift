// swift-tools-version: 6.0
//
// SubstrataKit holds everything below the app's UI, one library per layer, so the
// iOS and visionOS app targets share it all.
//
// macOS is listed only so `swift test` can run the codec tests on a Mac without a
// simulator. The app itself targets iOS 18 and visionOS 2.

import PackageDescription

let package = Package(
    name: "SubstrataKit",
    platforms: [
        .iOS(.v18),
        .visionOS(.v2),
        .macOS(.v15),
    ],
    products: [
        .library(name: "SubstrataProtocol", targets: ["SubstrataProtocol"]),
        .library(name: "SubstrataNet", targets: ["SubstrataNet"]),
        .library(name: "SubstrataWorld", targets: ["SubstrataWorld"]),
        .library(name: "SubstrataAssets", targets: ["SubstrataAssets"]),
        .library(name: "SubstrataRender", targets: ["SubstrataRender"]),
    ],
    targets: [
        // Wire format: binary reader and writer, message ids and the message types.
        // Pure Swift, no I/O, so it is easy to test against golden fixtures.
        .target(name: "SubstrataProtocol", dependencies: ["CZstd"]),

        // Zstandard decompression (vendored C, see Sources/CZstd/README.md). Servers compress
        // the parcels and objects they send on connect.
        .target(
            name: "CZstd",
            exclude: ["README.md", "LICENSE"],
            sources: ["lib/common", "lib/decompress"],
            publicHeadersPath: "include",
            cSettings: [
                .define("ZSTD_DISABLE_ASM", to: "1"),
                .define("ZSTD_LEGACY_SUPPORT", to: "0"),
                .define("DEBUGLEVEL", to: "0"),
                .headerSearchPath("lib"),
            ]
        ),

        // The TLS connection to a Substrata server, the handshake and the message loop.
        .target(name: "SubstrataNet", dependencies: ["SubstrataProtocol"]),

        // The client's copy of the world (objects and parcels) and which areas to ask for.
        // Pure Swift with no I/O, fed with decoded server messages.
        .target(name: "SubstrataWorld", dependencies: ["SubstrataProtocol"], resources: [.copy("Vehicles")]),

        // Models and textures: the resource cache and loader, the .bmesh decoder and .basis textures.
        .target(name: "SubstrataAssets", dependencies: ["SubstrataProtocol", "SubstrataNet", "CZstd", "CMeshopt", "CBasisu", "COpenEXR"]),

        // meshoptimizer's vertex and index decoders and filters (vendored C++, see
        // Sources/CMeshopt/README.md). Optimised .bmesh meshes are encoded with them.
        // RealityKit scene building. The parts that don't need RealityKit (placement, mesh
        // data, material values) are plain Swift so they test anywhere.
        .target(
            name: "SubstrataRender",
            dependencies: ["SubstrataAssets", "SubstrataProtocol", "SubstrataWorld"],
            resources: [.copy("Materials/Lightmap.usda"), .copy("Materials/VertexColour.usda"), .copy("Materials/ChunkUnlit.usda"), .copy("Materials/Terrain.usda"), .copy("Materials/Snow.usda"), .copy("Avatars"), .copy("Trees"), .copy("Sounds")]
        ),

        .target(
            name: "CMeshopt",
            exclude: ["README.md", "LICENSE.md"],
            sources: ["src"],
            publicHeadersPath: "include"
        ),

        // The Basis Universal transcoder (vendored C++, see Sources/CBasisu/README.md), with a
        // small C wrapper. Servers send textures as ETC1S .basis files. Only the ETC1, ETC2,
        // ASTC and RGBA outputs are compiled in.
        .target(
            name: "CBasisu",
            exclude: ["README.md", "LICENSE"] + [
                // Tables #included by basisu_transcoder.cpp.
                "transcoder/basisu_transcoder_tables_astc.inc",
                "transcoder/basisu_transcoder_tables_astc_0_255.inc",
                "transcoder/basisu_transcoder_tables_atc_55.inc",
                "transcoder/basisu_transcoder_tables_atc_56.inc",
                "transcoder/basisu_transcoder_tables_bc7_m5_alpha.inc",
                "transcoder/basisu_transcoder_tables_bc7_m5_color.inc",
                "transcoder/basisu_transcoder_tables_dxt1_5.inc",
                "transcoder/basisu_transcoder_tables_dxt1_6.inc",
                "transcoder/basisu_transcoder_tables_pvrtc2_45.inc",
                "transcoder/basisu_transcoder_tables_pvrtc2_alpha_33.inc",
            ],
            sources: ["src", "transcoder/basisu_transcoder.cpp"],
            publicHeadersPath: "include",
            cxxSettings: [
                .define("BASISD_SUPPORT_KTX2", to: "0"),
                .define("BASISD_SUPPORT_KTX2_ZSTD", to: "0"),
                .define("BASISD_SUPPORT_DXT1", to: "0"),
                .define("BASISD_SUPPORT_DXT5A", to: "0"),
                .define("BASISD_SUPPORT_BC7_MODE5", to: "0"),
                .define("BASISD_SUPPORT_PVRTC1", to: "0"),
                .define("BASISD_SUPPORT_UASTC", to: "0"),
                .define("BASISD_SUPPORT_ATC", to: "0"),
                .define("BASISD_SUPPORT_ETC2_EAC_RG11", to: "0"),
                .define("BASISD_SUPPORT_FXT1", to: "0"),
                .define("BASISD_SUPPORT_PVRTC2", to: "0"),
                .define("BASISD_SUPPORT_UASTC_HDR", to: "0"),
            ]
        ),

        // Golden fixtures written by the upstream C++ (see Tools/GoldenFixtures). Tests only.
        // OpenEXRCore, for EXR lightmaps (DWAB compressed, which ImageIO can't read). HTJ2K and zstd
        // compression are left out; see Sources/COpenEXR/README.md.
        .target(
            name: "COpenEXR",
            exclude: ["README.md", "LICENSE.md", "deflate"],
            sources: ["OpenEXRCore", "src"],
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("config"),
                .headerSearchPath("OpenEXRCore"),
            ]
        ),

        .target(
            name: "SubstrataTestFixtures",
            resources: [.copy("Fixtures")]
        ),

        .testTarget(
            name: "SubstrataProtocolTests",
            dependencies: ["SubstrataProtocol", "SubstrataTestFixtures"]
        ),
        .testTarget(
            name: "SubstrataNetTests",
            dependencies: ["SubstrataNet", "SubstrataProtocol", "SubstrataTestFixtures"]
        ),
        .testTarget(
            name: "SubstrataAssetsTests",
            dependencies: ["SubstrataAssets", "SubstrataNet", "SubstrataProtocol", "SubstrataTestFixtures"]
        ),
        .testTarget(
            name: "SubstrataRenderTests",
            dependencies: ["SubstrataRender", "SubstrataAssets", "SubstrataProtocol", "SubstrataWorld", "SubstrataTestFixtures"]
        ),
        .testTarget(
            name: "SubstrataWorldTests",
            dependencies: ["SubstrataWorld", "SubstrataProtocol"]
        ),
    ]
)
