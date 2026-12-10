#if os(macOS)
import Foundation

enum NotrailMCPSetup {
    enum Client: Sendable {
        case codex
        case claudeCode

        var command: String {
            switch self {
            case .codex: "codex"
            case .claudeCode: "claude"
            }
        }
    }

    enum RegistrationFailure: Error {
        case clientUnavailable
        case existingRegistration
        case failed
    }

    private struct CommandResult {
        let status: Int32
        let output: Data
        let errors: Data
    }

    static var executable: URL? {
        guard let url = Bundle.main.url(forAuxiliaryExecutable: "notrail-mcp"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    static func register(_ client: Client, executable: URL) throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable.path) else { throw RegistrationFailure.failed }
        var environment = ProcessInfo.processInfo.environment
        let home = fm.homeDirectoryForCurrentUser
        let inheritedPath = environment["PATH", default: ""].split(separator: ":").map(String.init)
        let paths = inheritedPath.filter { $0.hasPrefix("/") } + [
            home.appending(path: ".local/bin").path,
            home.appending(path: ".npm-global/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ]
        var candidates = paths.map { URL(filePath: $0, directoryHint: .isDirectory).appending(component: client.command) }
        if client == .codex {
            candidates.append(home.appending(path: "Applications/Codex.app/Contents/Resources/codex"))
            candidates.append(URL(filePath: "/Applications/Codex.app/Contents/Resources/codex"))
        }
        guard let cli = candidates.first(where: { url in
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDirectory)
                && !isDirectory.boolValue && fm.isExecutableFile(atPath: url.path)
        }) else {
            throw RegistrationFailure.clientUnavailable
        }
        environment["PATH"] = ([cli.deletingLastPathComponent().path] + paths).joined(separator: ":")

        do {
            var arguments = ["mcp", "add"]
            switch client {
            case .codex:
                let query = try run(cli, arguments: ["mcp", "get", "notrail", "--json"], environment: environment)
                let entry = try codexRegistration(query)
                if let entry {
                    try checkExisting(entry, executable: executable)
                    return
                }
            case .claudeCode:
                let directory = environment["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
                if let entry = try claudeRegistration(in: directory ?? home) {
                    try checkExisting(entry, executable: executable)
                    return
                }
                arguments += ["--transport", "stdio", "--scope", "user"]
            }
            let result = try run(cli, arguments: arguments + ["notrail", "--", executable.path],
                                 environment: environment)
            guard result.status == 0 else { throw RegistrationFailure.failed }
        } catch let failure as RegistrationFailure {
            throw failure
        } catch {
            throw RegistrationFailure.failed
        }
    }

    private static func codexRegistration(_ result: CommandResult) throws -> [String: Any]? {
        if result.status == 0,
           let entry = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any] {
            return entry
        }
        let output = String(decoding: result.output + [0x0A] + result.errors, as: UTF8.self)
        let missing = ["No MCP server named 'notrail' found.", "No MCP server named 'notrail' found in configuration."]
        if result.status == 1, output.split(whereSeparator: \.isNewline).contains(where: { line in
            missing.contains(String(line)) || missing.contains(String(line.trimmingPrefix("Error: ")))
        }) {
            return nil
        }
        throw RegistrationFailure.failed
    }

    private static func claudeRegistration(in directory: URL) throws -> [String: Any]? {
        let config = directory.appending(component: ".claude.json")
        let data: Data
        do {
            data = try Data(contentsOf: config)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RegistrationFailure.failed
        }
        guard let servers = root["mcpServers"] else { return nil }
        guard let servers = servers as? [String: Any] else { throw RegistrationFailure.failed }
        guard let existing = servers["notrail"] else { return nil }
        guard let entry = existing as? [String: Any] else { throw RegistrationFailure.existingRegistration }
        return entry
    }

    private static func checkExisting(_ entry: [String: Any], executable: URL) throws {
        let transport = entry["transport"] as? [String: Any] ?? entry
        guard (entry["enabled"] as? Bool) != false,
              (transport["type"] as? String ?? "stdio") == "stdio",
              let command = transport["command"] as? String, command.hasPrefix("/"),
              URL(filePath: command).resolvingSymlinksInPath() == executable.resolvingSymlinksInPath() else {
            throw RegistrationFailure.existingRegistration
        }
        if let arguments = transport["args"], !(arguments is NSNull) {
            guard let args = arguments as? [String], args.isEmpty || args == ["--allow-writes"] else {
                throw RegistrationFailure.existingRegistration
            }
        }
        if let environment = transport["env"], !(environment is NSNull) {
            guard let overrides = environment as? [String: Any], overrides.isEmpty else {
                throw RegistrationFailure.existingRegistration
            }
        }
        if let environmentVariables = transport["env_vars"], !(environmentVariables is NSNull) {
            guard let variables = environmentVariables as? [String], variables.isEmpty else {
                throw RegistrationFailure.existingRegistration
            }
        }
    }

    private static func run(_ executable: URL, arguments: [String], environment: [String: String]) throws -> CommandResult {
        let fm = FileManager.default
        let logs = fm.temporaryDirectory.appending(component: "notrail-mcp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: logs, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: logs) }

        let outputURL = logs.appending(component: "stdout")
        let errorURL = logs.appending(component: "stderr")
        guard fm.createFile(atPath: outputURL.path, contents: nil),
              fm.createFile(atPath: errorURL.path, contents: nil) else { throw RegistrationFailure.failed }
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        let errors = try FileHandle(forWritingTo: errorURL)
        defer { try? errors.close() }

        let command = Process()
        command.executableURL = executable
        command.arguments = arguments
        command.environment = environment
        command.currentDirectoryURL = URL(filePath: "/", directoryHint: .isDirectory)
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = output
        command.standardError = errors
        let completed = DispatchSemaphore(value: 0)
        command.terminationHandler = { _ in completed.signal() }
        try command.run()
        guard completed.wait(timeout: .now() + 20) == .success else {
            command.terminate()
            throw RegistrationFailure.failed
        }
        guard command.terminationReason == .exit else { throw RegistrationFailure.failed }
        return try CommandResult(status: command.terminationStatus, output: Data(contentsOf: outputURL),
                                 errors: Data(contentsOf: errorURL))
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
