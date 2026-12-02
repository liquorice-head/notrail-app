#if os(macOS)
import Foundation

enum NotrailMCPSetup {
    static var executable: URL? {
        guard let url = Bundle.main.url(forAuxiliaryExecutable: "notrail-mcp"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func configuration(executable: URL) throws -> String {
        let entry: [String: Any] = ["command": executable.path, "args": [String]()]
        let data = try JSONSerialization.data(withJSONObject: ["mcpServers": ["notrail": entry]],
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    static func package(executable: URL, version: String, in directory: URL) throws -> URL {
        let fm = FileManager.default
        let workspace = directory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
        let contents = workspace.appending(component: "Contents", directoryHint: .isDirectory)
        let server = contents.appending(component: "server", directoryHint: .isDirectory)
        try fm.createDirectory(at: server, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workspace) }

        let entry = "server/notrail-mcp"
        try fm.copyItem(at: executable, to: contents.appending(path: entry))
        let configuration: [String: Any] = ["command": "${__dirname}/" + entry, "args": [String]()]
        let manifest: [String: Any] = [
            "manifest_version": "0.3",
            "name": "notrail-mcp",
            "display_name": "Notrail MCP",
            "version": version,
            "description": "Search and read your Notrail notes on this Mac.",
            "author": ["name": "Notrail"],
            "server": ["type": "binary", "entry_point": entry, "mcp_config": configuration],
            "compatibility": ["platforms": ["darwin"]],
        ]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: contents.appending(component: "manifest.json"))

        let temporaryArchive = workspace.appending(component: "Notrail MCP.mcpb")
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--norsrc", contents.path, temporaryArchive.path]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationReason == .exit, zip.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let archive = directory.appending(component: temporaryArchive.lastPathComponent)
        try Data(contentsOf: temporaryArchive).write(to: archive, options: .atomic)
        return archive
    }
}
#endif
