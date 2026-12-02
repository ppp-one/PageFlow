// swift-tools-version: 6.1
//
// Local build of PageFlow with the Swift 6.1 Command Line Tools and the
// macOS 15 SDK, without Xcode. See scripts/build-local.sh.
//
// The Xcode project uses Swift 6.2 settings (default MainActor isolation and
// approachable concurrency). Swift 6.1 does not have them, so this package
// turns on the parts that Swift 6.1 does have.
import Foundation
import PackageDescription

// PAGEFLOW_LOCAL_SNAPSHOT=1 builds the separate test app that can save
// pictures of its own window (PageFlow/Utilities/LocalSnapshot.swift).
let snapshotSettings: [SwiftSetting] =
    ProcessInfo.processInfo.environment["PAGEFLOW_LOCAL_SNAPSHOT"] == "1" ? [.define("LOCAL_SNAPSHOT")] : []

// Local voice models for Read Aloud: the sherpa-onnx static libraries that
// scripts/fetch-sherpa-onnx.sh downloads (Vendor/sherpa-onnx/README.md).
// Without them the app builds with the Mac's own voices only.
let sherpa = Context.packageDirectory + "/Vendor/sherpa-onnx"
let hasVoiceModels = FileManager.default.fileExists(atPath: sherpa + "/lib/libsherpa-onnx-c-api.a")
    && FileManager.default.fileExists(atPath: sherpa + "/CSherpaOnnx/include/c-api.h")
let voiceModelSettings: [SwiftSetting] = hasVoiceModels ? [.define("LOCAL_VOICE_MODELS")] : []
let voiceModelDependencies: [Target.Dependency] = hasVoiceModels ? ["CSherpaOnnx"] : []
let voiceModelTargets: [Target] = hasVoiceModels ? [.target(name: "CSherpaOnnx", path: "Vendor/sherpa-onnx/CSherpaOnnx")] : []
let voiceModelLinking: [LinkerSetting] = hasVoiceModels
    ? [.unsafeFlags(["-L" + sherpa + "/lib"])]
        + ["sherpa-onnx-c-api", "sherpa-onnx-core", "sherpa-onnx-fst", "sherpa-onnx-fstfar", "sherpa-onnx-kaldifst-core",
           "kaldi-decoder-core", "kaldi-native-fbank-core", "kissfft-float", "piper_phonemize", "espeak-ng", "ucd",
           "ssentencepiece_core", "onnxruntime", "c++"].map { LinkerSetting.linkedLibrary($0) }
    : []

let package = Package(
    name: "PageFlowLocal",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "Vendor/swift-markdown-engine"),
        .package(path: "Vendor/EPUBKit"),
        .package(url: "https://github.com/mgriebling/SwiftMath", exact: "1.7.3"),
    ],
    targets: [
        .executableTarget(
            name: "PageFlow",
            dependencies: [
                .product(name: "MarkdownEngine", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineLatex", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineCodeBlocks", package: "swift-markdown-engine"),
                .product(name: "MarkdownEngineMermaid", package: "swift-markdown-engine"),
                .product(name: "EPUBKit", package: "EPUBKit"),
                .product(name: "SwiftMath", package: "SwiftMath"),
            ] + voiceModelDependencies,
            // Written by scripts/add-default-mainactor.py from PageFlow/.
            path: "LocalBuild/Sources/PageFlow",
            swiftSettings: [
                .swiftLanguageMode(.v5),
                .enableUpcomingFeature("MemberImportVisibility"),
                .enableUpcomingFeature("DisableOutwardActorInference"),
                .enableUpcomingFeature("GlobalActorIsolatedTypesUsability"),
                .enableUpcomingFeature("InferSendableFromCaptures"),
            ] + snapshotSettings + voiceModelSettings,
            linkerSettings: voiceModelLinking
        ),
    ] + voiceModelTargets
)
