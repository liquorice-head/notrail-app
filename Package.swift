// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Public source distributions omit the internal UI-test sample library.
let samplesFile = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Sources/NotesCore/DebugSampleLibrary.swift")
let sampleSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: samplesFile.path)
    ? [.define("NOTRAIL_DEBUG_SAMPLES", .when(configuration: .debug))]
    : []

let package = Package(
    name: "NotesPrototype",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "NotesCore", targets: ["NotesCore"]),
        .executable(name: "notes-mcp", targets: ["NotesMCP"]),
    ],
    targets: [
        .target(name: "NotesCore", swiftSettings: sampleSettings),
        .executableTarget(name: "NotesMCP", dependencies: ["NotesCore"]),
        .testTarget(name: "NotesCoreTests", dependencies: ["NotesCore"]),
    ]
)
