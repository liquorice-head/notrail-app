import CryptoKit
import Foundation
import Observation
#if os(iOS)
import os
#endif

enum LocalModel: String, Sendable, CaseIterable {
    case qwen35 = "Qwen3.5-4B-4bit"
    case qwen4 = "Qwen3-4B-4bit"
    case gemma4 = "Gemma-4-E4B-it-Text-MLX-4bit"
    case qwen8 = "Qwen3-8B-4bit"

    // Keep previous installs addressable for migration and explicit removal only.
    var retired: Bool { self == .qwen8 }
    static let catalog = allCases.filter { !$0.retired }
    static let defaultModel = LocalModel.qwen35

    var title: String {
        switch self {
        case .qwen35: "Qwen3.5 4B"
        case .qwen4: "Qwen3 4B"
        case .gemma4: "Gemma 4 E4B"
        case .qwen8: "Qwen3 8B"
        }
    }

    var size: Int64 { files.reduce(0) { $0 + $1.size } }

    // The process allowance already accounts for the running app. Reserve
    // space for the tokenizer, Metal and the first short prompt.
    var mobileLoadBudget: Int { Int(size) + 512 * 1024 * 1024 }

    // Budget BF16 keys and values using the pinned text configurations.
    // MLX grows the cache in 256-token blocks and computes one token ahead.
    func mobileOutputLimit(availableAfterLoad: Int, prompt: Int, requested: Int, firstPassage: Bool) -> Int {
        var workspace = (firstPassage ? 320 : 192) * 1024 * 1024
        let bytesPerToken: Int
        switch self {
        case .qwen35:
            // 8 full-attention layers. The other 24 use a fixed recurrent
            // state (32 x 128 x 128 FP32 per layer) plus convolution buffers.
            workspace += 52 * 1024 * 1024
            bytesPerToken = 8 * 4 * 256 * 2 * 2
        case .qwen4:
            bytesPerToken = 36 * 8 * 128 * 2 * 2
        case .gemma4:
            // Upper bound without relying on KV sharing or window eviction.
            bytesPerToken = (35 * 256 + 7 * 512) * 2 * 2 * 2
        case .qwen8:
            return 0
        }
        let block = 256
        // Allow for overlapping buffers while MLX grows the cache.
        let blockCost = block * bytesPerToken * 3 / 2
        let blocks = max(0, availableAfterLoad - workspace) / blockCost
        return max(0, min(requested, blocks * block - prompt - 1))
    }

    var supported: Bool {
        guard !retired else { return false }
        #if os(iOS)
        return os_proc_available_memory() >= mobileLoadBudget
        #else
        return ProcessInfo.processInfo.physicalMemory >= (self == .qwen4 ? 6 : 8) * 1_000_000_000
        #endif
    }
    var directory: URL { URL.applicationSupportDirectory.appending(path: "LocalModels/\(rawValue)") }
    // The Mac benchmark stored the same pinned model in the user's cache.
    private var cached: URL { URL.cachesDirectory.appending(path: "Notrail-MLX/\(rawValue)") }
    var installedURL: URL? {
        for root in [directory, cached] {
            if files.allSatisfy({ file in
                #if os(iOS)
                if file.name == Self.weights {
                    guard let url = weightsURL(in: root) else { return false }
                    return file.matches(url)
                }
                #endif
                return file.matches(root.appending(path: file.name))
            }) { return root }
        }
        return nil
    }
    var revision: String {
        switch self {
        case .qwen35: "0e7ffd5c629ef7719d4cbc04069232580bfa9d9c"
        case .gemma4: "da76496efe4486235e6e0aa9315203e27b957bcd"
        case .qwen4: "4dcb3d101c2a062e5c1d4bb173588c54ea6c4d25"
        case .qwen8: "545dc4251c05440727734bcd94334791f6ab0192"
        }
    }

    struct File: Sendable {
        let name: String
        let size: Int64
        let digest: String

        func matches(_ url: URL) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size == size
        }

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
        switch self {
        case .qwen35:
            [
                File(name: "config.json", size: 3366,
                     digest: "f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa"),
                File(name: "tokenizer_config.json", size: 1139,
                     digest: "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
                File(name: "tokenizer.json", size: 19989343,
                     digest: "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
                File(name: "chat_template.jinja", size: 7756,
                     digest: "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
                File(name: "model.safetensors", size: 3034300695,
                     digest: "5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db"),
            ]
        case .gemma4:
            [
                File(name: "config.json", size: 6628,
                     digest: "780ccb3a514a5f1ced161d383f948fc22eca9b84b752ca19494f625bd9bad7a6"),
                File(name: "tokenizer_config.json", size: 2740,
                     digest: "080d9e1aff284e2f6043889cd05367966f7c7b80e025fbc0b06745e218158656"),
                File(name: "tokenizer.json", size: 32169626,
                     digest: "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
                File(name: "chat_template.jinja", size: 17336,
                     digest: "2f1b4d75d067bae3fe44e676721c7f077d243bc007156cb9c2f8b5836613d082"),
                File(name: "generation_config.json", size: 208,
                     digest: "d4226bbe3117d2d253ba4609720ba82c6c4ce4627a9a6ae05387c78983ac03de"),
                File(name: "LICENSE", size: 11358,
                     digest: "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
                File(name: "model.safetensors", size: 4198925844,
                     digest: "16900c33eaabdb06be5378c4261aa73b09566d4c8b668382e2f4c86bb53759cd"),
            ]
        case .qwen4, .qwen8:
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
    }

    var stagingDirectory: URL {
        directory.deletingLastPathComponent().appending(path: ".download-\(rawValue)-\(revision)")
    }

    func remoteURL(for file: File) -> URL {
        let owner = self == .gemma4 ? "Anotos" : "mlx-community"
        return URL(string: "https://huggingface.co/\(owner)/\(rawValue)/resolve/\(revision)/\(file.name)")!
    }

    func installVerifiedFiles() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: directory.path) {
            _ = try manager.replaceItemAt(directory, withItemAt: stagingDirectory)
        } else {
            try manager.moveItem(at: stagingDirectory, to: directory)
        }
        #if os(iOS)
        try publishWeights(in: directory)
        #endif
    }

    struct InferenceSnapshot: Sendable {
        let directory: URL

        func remove() {
            #if os(iOS)
            try? FileManager.default.removeItem(at: directory)
            #endif
        }
    }

    func inferenceSnapshot(at root: URL) async throws -> InferenceSnapshot {
        #if os(iOS)
        let worker = Task.detached(priority: .userInitiated) {
            try makeSnapshot(at: root)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        #else
        return InferenceSnapshot(directory: root)
        #endif
    }

    #if os(iOS)
    // Only the weights live in Documents. Keep private configuration, staging and
    // the note library outside the directory exposed to Files and iPhone Storage.
    private static let weights = "model.safetensors"
    fileprivate static let documents = URL.documentsDirectory
    static let snapshots = URL.temporaryDirectory.appending(path: "NotrailModelSnapshots")

    private struct Receipt: Codable {
        let name: String
        let inode: UInt64
        let modified: Int
        let nanoseconds: Int

        var url: URL { LocalModel.documents.appending(component: name) }

        init(name: String, source: URL) throws {
            var info = stat()
            guard lstat(source.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw AIError.invalidModel
            }
            self.name = name
            inode = info.st_ino
            modified = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }

        // A replacement with the same name is a user file. Never delete it.
        func matches(_ candidate: URL) throws -> Bool {
            var info = stat()
            guard lstat(candidate.path, &info) == 0 else {
                if errno == ENOENT { return false }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return info.st_mode & S_IFMT == S_IFREG && info.st_ino == inode
                && info.st_mtimespec.tv_sec == modified && info.st_mtimespec.tv_nsec == nanoseconds
        }

        static func read(in root: URL) -> Self? {
            guard let data = try? Data(contentsOf: root.appending(path: ".weights.json")) else { return nil }
            return try? JSONDecoder().decode(Self.self, from: data)
        }
    }

    private func publishWeights(in root: URL) throws {
        let manager = FileManager.default
        var source = root.appending(path: Self.weights)
        try manager.createDirectory(at: Self.documents, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try source.setResourceValues(attributes)
        for name in ["\(title).safetensors", "\(title) \(UUID().uuidString).safetensors"] {
            let receipt = try Receipt(name: name, source: source)
            // Record the destination before the atomic move. If interrupted,
            // the original private file takes precedence and can be migrated again.
            try JSONEncoder().encode(receipt).write(to: root.appending(path: ".weights.json"), options: .atomic)
            if renamex_np(source.path, receipt.url.path, UInt32(RENAME_EXCL)) == 0 { return }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        throw AIError.invalidModel
    }

    private func weightsURL(in root: URL) -> URL? {
        let legacy = root.appending(path: Self.weights)
        if FileManager.default.fileExists(atPath: legacy.path) { return legacy }
        guard let receipt = Receipt.read(in: root), (try? receipt.matches(receipt.url)) == true else { return nil }
        return receipt.url
    }

    // Only run the small metadata checks on launch. A missing file while
    // protected data is unavailable must not be mistaken for a deletion.
    fileprivate func refreshDocument() throws -> Bool {
        var removed = false
        for root in [directory, cached] {
            if FileManager.default.fileExists(atPath: root.appending(path: Self.weights).path) {
                if installedURL == root { try publishWeights(in: root) }
            } else if let receipt = Receipt.read(in: root), try !receipt.matches(receipt.url) {
                try removePrivateFiles(in: root)
                removed = true
            }
        }
        return removed
    }

    private func makeSnapshot(at root: URL) throws -> InferenceSnapshot {
        guard let weights = weightsURL(in: root) else { throw AIError.missingModel }
        let target = Self.snapshots.appending(component: UUID().uuidString)
        let snapshot = InferenceSnapshot(directory: target)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        do {
            // The model loader enumerates this directory. Only include known files.
            // Use copy-on-write clones to avoid duplicating multi-gigabyte weights.
            for file in files {
                try Task.checkCancellation()
                let source = file.name == Self.weights ? weights : root.appending(path: file.name)
                let destination = target.appending(path: file.name)
                var error: NSError?
                var cloned = false
                NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &error) { url in
                    cloned = clonefile(url.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0
                }
                if let error { throw error }
                guard cloned, file.matches(destination) else { throw AIError.invalidModel }
                // Verify the stable clone. An editor may change or remove the
                // original even while a previous request is still running.
                if file.name == Self.weights { try file.verify(destination) }
            }
            return snapshot
        } catch {
            snapshot.remove()
            throw error
        }
    }

    fileprivate func removeDocument(in root: URL) throws {
        guard let receipt = Receipt.read(in: root), try receipt.matches(receipt.url) else { return }
        var error: NSError?
        var removalError: Error?
        NSFileCoordinator().coordinate(writingItemAt: receipt.url, options: .forDeleting, error: &error) { url in
            do {
                if try receipt.matches(url) { try FileManager.default.removeItem(at: url) }
            } catch { removalError = error }
        }
        if let error = error ?? removalError { throw error }
    }
    #endif

    fileprivate func removePrivateFiles(in root: URL) throws {
        let manager = FileManager.default
        var names = files.reversed().map(\.name)
        #if os(iOS)
        names.append(".weights.json")
        #endif
        for name in names {
            let url = root.appending(path: name)
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        }
        if try manager.contentsOfDirectory(atPath: root.path).isEmpty { try manager.removeItem(at: root) }
    }
}

@MainActor @Observable
final class LocalModels {
    static let shared = LocalModels()
    var active: LocalModel? {
        didSet {
            #if os(iOS)
            if active == nil { refreshDocuments() }
            #endif
        }
    }
    private(set) var progress: [LocalModel: Double] = [:]
    private var revision = 0
    var error: String?
    @ObservationIgnored private lazy var transfers = ModelDownload(owner: self)

    func restoreDownloads() {
        // Retired transfers cannot be resumed. Release only known temporary
        // download files, leaving any installed weights under user control.
        for model in LocalModel.allCases where model.retired {
            if FileManager.default.fileExists(atPath: model.stagingDirectory.path) {
                try? model.removePrivateFiles(in: model.stagingDirectory)
            }
        }
        #if os(iOS)
        if active == nil { try? FileManager.default.removeItem(at: LocalModel.snapshots) }
        refreshDocuments()
        #endif
        transfers.restore()
    }

    #if os(iOS)
    @ObservationIgnored private var documentChanges: DispatchSourceFileSystemObject?

    // Files can delete a model alongside Notrail in an iPad split view without
    // a scene transition. The observer belongs to the app-wide model store.
    private func watchDocuments() {
        guard documentChanges == nil else { return }
        let fd = open(LocalModel.documents.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refreshDocuments() }
        }
        documentChanges = source
        source.activate()
    }

    func refreshDocuments() {
        watchDocuments()
        for model in LocalModel.allCases where active != model && progress[model] == nil {
            do {
                if try model.refreshDocument() { selectRemainingModel(afterRemoving: model) }
            } catch { self.error = AIError.invalidModel.localizedDescription }
        }
        revision += 1
    }
    #endif

    private func selectRemainingModel(afterRemoving model: LocalModel) {
        if AISettings.model == model, !installed(model),
           let other = LocalModel.catalog.first(where: { $0 != model && installed($0) }) {
            AISettings.model = other
        }
    }

    func backgroundEvents(identifier: String, completion: @escaping () -> Void) {
        transfers.backgroundEvents(identifier: identifier, completion: completion)
    }

    func installed(_ model: LocalModel) -> Bool {
        _ = revision
        return model.installedURL != nil
    }

    func download(_ model: LocalModel) {
        guard active != model else { error = AIError.busy.localizedDescription; return }
        guard !model.retired, progress[model] == nil, !installed(model) else { return }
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
        if installed, !model.retired { AISettings.model = model }
        revision += 1
    }

    func remove(_ model: LocalModel) {
        guard active != model, progress[model] == nil else { error = AIError.busy.localizedDescription; return }
        guard let installed = model.installedURL else { return }
        #if os(iOS)
        guard active == nil else { error = AIError.busy.localizedDescription; return }
        active = model
        Task {
            defer { active = nil }
            do {
                try await Task.detached { try model.removeDocument(in: installed) }.value
                try model.removePrivateFiles(in: installed)
                selectRemainingModel(afterRemoving: model)
            } catch { self.error = AIError.remove.localizedDescription }
        }
        #else
        do {
            try model.removePrivateFiles(in: installed)
            selectRemainingModel(afterRemoving: model)
        } catch { self.error = AIError.remove.localizedDescription }
        revision += 1
        #endif
    }
}
