import CryptoKit
import Foundation
import Observation
#if os(iOS)
import os
#endif

enum LocalModel: String, Sendable, CaseIterable {
    case qwen4 = "Qwen3-4B-4bit"
    case qwen8 = "Qwen3-8B-4bit"

    var title: String { self == .qwen4 ? "Qwen3 4B" : "Qwen3 8B" }
    var size: Int64 { self == .qwen4 ? 2_278_969_756 : 4_623_782_544 }

    // Downloading weights is useful only if the process can also load them.
    // Leave room for the tokenizer, temporary Metal buffers and attention cache.
    func fitsMobileMemory(physical: UInt64, available: Int) -> Bool {
        physical >= (self == .qwen4 ? 5 : 9) * 1_000_000_000
            && available > Int(size) + 1_200_000_000
    }

    var supported: Bool {
        #if os(macOS)
        return ProcessInfo.processInfo.physicalMemory >= (self == .qwen4 ? 6 : 10) * 1_000_000_000
        #elseif os(iOS)
        return fitsMobileMemory(physical: ProcessInfo.processInfo.physicalMemory,
                                available: os_proc_available_memory())
        #else
        return ProcessInfo.processInfo.physicalMemory >= (self == .qwen4 ? 5 : 9) * 1_000_000_000
        #endif
    }
    var directory: URL { URL.applicationSupportDirectory.appending(path: "LocalModels/\(rawValue)") }
    // The Mac benchmark stored the same pinned model in the user's cache.
    private var cached: URL { URL.cachesDirectory.appending(path: "Notrail-MLX/\(rawValue)") }
    var installedURL: URL? {
        for root in [directory, cached] {
            if files.allSatisfy({ file in
                let url = root.appending(path: file.name)
                let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                return info?.isRegularFile == true && info?.fileSize == Int(file.size)
            }) { return root }
        }
        return nil
    }
    var revision: String {
        self == .qwen4 ? "4dcb3d101c2a062e5c1d4bb173588c54ea6c4d25" : "545dc4251c05440727734bcd94334791f6ab0192"
    }

    struct File: Sendable {
        let name: String
        let size: Int64
        let digest: String

        func verify(_ url: URL) throws {
            let data = try FileHandle(forReadingFrom: url)
            defer { try? data.close() }
            var hash = SHA256()
            var length: Int64 = 0
            while true {
                try Task.checkCancellation()
                // FileHandle can retain autoreleased buffers until the entire worker returns.
                // Drain them per chunk, including during recovery on a cold launch.
                let count = try autoreleasepool { () throws -> Int in
                    guard let block = try data.read(upToCount: 2 * 1024 * 1024) else { return 0 }
                    hash.update(data: block)
                    return block.count
                }
                if count == 0 { break }
                length += Int64(count)
            }
            guard length == size, hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
                throw AIError.invalidModel
            }
        }
    }

    var files: [File] {
        [
            File(name: "special_tokens_map.json", size: 613,
                 digest: "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
            File(name: "added_tokens.json", size: 707,
                 digest: "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
            File(name: "config.json", size: self == .qwen4 ? 937 : 939,
                 digest: self == .qwen4 ? "b5efdcf3b0035a3638e7228dad4d85f5c4a23f156eb7cdb0b44c8366a5d34d9b" : "e5485285fd7e289e76e9cffa112f6dc2e3426519082f7db9b69041589f81a218"),
            File(name: "tokenizer_config.json", size: 9706,
                 digest: "253153d0738ceb4c668d2eff957714dd2bea0b56de772a9fdccd96cbf517e6a0"),
            File(name: "model.safetensors.index.json", size: self == .qwen4 ? 63924 : 64065,
                 digest: self == .qwen4 ? "f7825defe5865d179c3b593173d37056be5f202dcb7153985cf74e75ecf1628b" : "3fb25463b4078b1fc27159daa605190029c2e965f533bf0b1b594f96cbfceb8a"),
            File(name: "merges.txt", size: 1671853,
                 digest: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            File(name: "vocab.json", size: 2776833,
                 digest: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
            File(name: "tokenizer.json", size: 11422654,
                 digest: "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            File(name: "model.safetensors", size: self == .qwen4 ? 2263022529 : 4607835174,
                 digest: self == .qwen4 ? "e240c0bdc0ebb0681bf0da0f98d9719fd6ebe269a3633f81542c13e81345651d" : "f2d29621aab300336ad645567ff38c42aac755513006ef4e8a579cf7ef5256d8"),
        ]
    }

    var stagingDirectory: URL {
        directory.deletingLastPathComponent().appending(path: ".download-\(rawValue)-\(revision)")
    }

    func remoteURL(for file: File) -> URL {
        URL(string: "https://huggingface.co/mlx-community/\(rawValue)/resolve/\(revision)/\(file.name)")!
    }

    func installVerifiedFiles() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: directory.path) {
            _ = try manager.replaceItemAt(directory, withItemAt: stagingDirectory)
        } else {
            try manager.moveItem(at: stagingDirectory, to: directory)
        }
    }
}

@MainActor @Observable
final class LocalModels {
    static let shared = LocalModels()
    var active: LocalModel?
    private(set) var progress: [LocalModel: Double] = [:]
    private var revision = 0
    var error: String?
    @ObservationIgnored private lazy var transfers = ModelDownload(owner: self)

    func restoreDownloads() { transfers.restore() }
    func backgroundEvents(identifier: String, completion: @escaping () -> Void) {
        transfers.backgroundEvents(identifier: identifier, completion: completion)
    }

    func installed(_ model: LocalModel) -> Bool {
        _ = revision
        return model.installedURL != nil
    }

    func download(_ model: LocalModel) {
        guard progress[model] == nil, !installed(model) else { return }
        guard model.supported else { error = AIError.memory.localizedDescription; return }
        error = nil
        transfers.start(model)
    }

    func cancel(_ model: LocalModel) { transfers.cancel(model) }

    func update(_ model: LocalModel, bytes: Int64) {
        progress[model] = min(0.999, Double(bytes) / Double(model.size))
    }

    func finish(_ model: LocalModel, failure: String? = nil, installed: Bool = false) {
        progress[model] = nil
        if let failure { error = failure }
        if installed { AISettings.model = model }
        revision += 1
    }

    func remove(_ model: LocalModel) {
        guard active != model else { error = AIError.busy.localizedDescription; return }
        guard let installed = model.installedURL else { return }
        do {
            // Only remove the files belonging to the selected model.
            for file in model.files.reversed() { try FileManager.default.removeItem(at: installed.appending(path: file.name)) }
            if try FileManager.default.contentsOfDirectory(atPath: installed.path).isEmpty {
                try FileManager.default.removeItem(at: installed)
            }
            if AISettings.model == model, let other = LocalModel.allCases.first(where: { $0 != model && self.installed($0) }) {
                AISettings.model = other
            }
        } catch { self.error = AIError.remove.localizedDescription }
        revision += 1
    }
}
