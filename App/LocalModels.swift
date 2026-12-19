import CryptoKit
import Foundation
import Observation

enum LocalModel: String, Sendable, CaseIterable {
    case qwen4 = "Qwen3-4B-4bit"
    case qwen8 = "Qwen3-8B-4bit"

    var title: String { self == .qwen4 ? "Qwen3 4B" : "Qwen3 8B" }
    var size: Int64 { self == .qwen4 ? 2_278_969_756 : 4_623_782_544 }
    var supported: Bool {
        #if os(macOS)
        return ProcessInfo.processInfo.physicalMemory >= (self == .qwen4 ? 6 : 10) * 1_000_000_000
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
            while let block = try data.read(upToCount: 2 * 1024 * 1024), !block.isEmpty {
                try Task.checkCancellation()
                length += Int64(block.count)
                hash.update(data: block)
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

    func fetch(progress: @escaping @Sendable (Double) -> Void) async throws {
        let manager = FileManager.default
        var stage = directory.deletingLastPathComponent().appending(path: UUID().uuidString)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: stage) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try stage.setResourceValues(values)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 24 * 3600
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var written: Int64 = 0
        for file in files {
            try Task.checkCancellation()
            let url = URL(string: "https://huggingface.co/mlx-community/\(rawValue)/resolve/\(revision)/\(file.name)")!
            let offset = written
            let observer = ModelTransfer { progress(min(0.999, Double(offset + $0) / Double(size))) }
            let (temporary, response) = try await session.download(for: URLRequest(url: url), delegate: observer)
            defer { try? manager.removeItem(at: temporary) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIError.download }
            let target = stage.appending(path: file.name)
            try manager.moveItem(at: temporary, to: target)
            try file.verify(target)
            written += file.size
        }
        try Task.checkCancellation()
        if manager.fileExists(atPath: directory.path) {
            _ = try manager.replaceItemAt(directory, withItemAt: stage)
        } else {
            try manager.moveItem(at: stage, to: directory)
        }
    }
}

private final class ModelTransfer: NSObject, URLSessionDownloadDelegate {
    private let report: @Sendable (Int64) -> Void
    init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        report(totalBytesWritten)
    }
}

@MainActor @Observable
final class LocalModels {
    static let shared = LocalModels()
    var active: LocalModel?
    private(set) var progress: [LocalModel: Double] = [:]
    private var revision = 0
    var error: String?
    @ObservationIgnored private var jobs: [LocalModel: Task<Void, Never>] = [:]

    func installed(_ model: LocalModel) -> Bool {
        _ = revision
        return model.installedURL != nil
    }

    func download(_ model: LocalModel) {
        guard jobs[model] == nil, !installed(model), model.supported else { return }
        error = nil
        progress[model] = 0
        jobs[model] = Task {
            defer {
                jobs[model] = nil
                progress[model] = nil
                revision += 1
            }
            do {
                try await model.fetch { value in
                    Task { @MainActor in
                        if let old = self.progress[model], value > old + 0.001 { self.progress[model] = value }
                    }
                }
                AISettings.model = model
            } catch {
                if !Task.isCancelled { self.error = ((error as? AIError) ?? .download).localizedDescription }
            }
        }
    }

    func cancel(_ model: LocalModel) { jobs[model]?.cancel() }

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
