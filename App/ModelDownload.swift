import Foundation

/// One delegate for the lifetime of the app, including relaunches by the transfer daemon.
/// The session delivers all callbacks on the main queue. Hashing runs off that queue.
@MainActor
final class ModelDownload: NSObject, @preconcurrency URLSessionDownloadDelegate {
    private static let identifier = (Bundle.main.bundleIdentifier ?? "com.liquorice.notesprototype") + ".models.v1"
    private unowned let owner: LocalModels
    private var jobs: [LocalModel: Job] = [:]
    private var restored = false
    private var reconnecting = false
    private var completion: (() -> Void)?
    private var eventsDelivered = false

    private final class Job {
        let id: String
        let model: LocalModel
        let isRestored: Bool
        var tasks: [String: URLSessionDownloadTask] = [:]
        var bytes: [String: Int64] = [:]
        var verification: Task<Void, Never>?
        var lastReport: Int64 = 0
        #if os(iOS)
        var activity: ModelDownloadActivity?
        #endif

        init(_ model: LocalModel, id: String? = nil) {
            self.id = id ?? UUID().uuidString
            self.isRestored = id != nil
            self.model = model
        }
    }

    init(owner: LocalModels) { self.owner = owner }

    #if os(iOS)
    // Some systems reject a daemon transfer before it ever reaches the network.
    // Retry once in the running app, keeping continued processing when available.
    private lazy var directSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()
    #endif

    private lazy var session: URLSession = {
        #if os(iOS)
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        #else
        let config = URLSessionConfiguration.ephemeral
        #endif
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForResource = 24 * 3600
        config.waitsForConnectivity = true
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    private func key(_ model: LocalModel) -> String { Self.identifier + "." + model.rawValue }

    func restore() {
        guard !restored else { return }
        restored = true
        #if os(iOS)
        var retiredTransfer = false
        for model in LocalModel.allCases {
            guard let id = UserDefaults.standard.string(forKey: key(model)) else { continue }
            if model.retired {
                // Detach obsolete daemon transfers without touching installed files.
                UserDefaults.standard.removeObject(forKey: key(model))
                retiredTransfer = true
                continue
            }
            if model.installedURL != nil {
                UserDefaults.standard.removeObject(forKey: key(model))
                continue
            }
            jobs[model] = Job(model, id: id)
            owner.update(model, bytes: 0)
        }
        let pending = Array(jobs.values)
        guard !pending.isEmpty || retiredTransfer else { return }
        reconnecting = true
        Task {
            defer {
                reconnecting = false
                finishEventsIfReady()
            }
            let outstanding = await session.allTasks
            for task in outstanding where transfer(task) == nil { task.cancel() }
            for job in pending where jobs[job.model] === job {
                do {
                    try prepare(job, outstanding: outstanding, restoring: true)
                } catch { fail(job, error) }
            }
        }
        #endif
    }

    func backgroundEvents(identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.identifier else { completion(); return }
        self.completion = completion
        restore()
        _ = session
        finishEventsIfReady()
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        eventsDelivered = true
        finishEventsIfReady()
    }

    private func finishEventsIfReady() {
        guard eventsDelivered, !reconnecting, let handler = completion,
              !jobs.values.contains(where: { $0.verification != nil }) else { return }
        completion = nil
        eventsDelivered = false
        handler()
    }

    func start(_ model: LocalModel) {
        restore()
        guard !model.retired, jobs[model] == nil else { return }
        let job = Job(model)
        jobs[model] = job
        owner.update(model, bytes: 0)
        #if os(iOS)
        UserDefaults.standard.set(job.id, forKey: key(model))
        job.activity = ModelDownloadActivity(model: model) { [weak self, weak job] in
            guard let self, let job, self.jobs[model] === job else { return }
            self.cancel(model)
        }
        #endif
        do { try prepare(job, outstanding: [], restoring: false) }
        catch { fail(job, error) }
    }

    private func prepare(_ job: Job, outstanding: [URLSessionTask], restoring: Bool) throws {
        guard job.verification == nil else { return }
        let model = job.model
        var stage = model.stagingDirectory
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try stage.setResourceValues(attributes)
        var missing: [LocalModel.File] = []
        for file in model.files {
            let url = stage.appending(path: file.name)
            if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(file.size) {
                job.bytes[file.name] = file.size
            } else if let task = outstanding.first(where: { $0.taskDescription == job.id + "/" + file.name })
                        as? URLSessionDownloadTask {
                job.tasks[file.name] = task
                job.bytes[file.name] = max(0, task.countOfBytesReceived)
            } else {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                missing.append(file)
            }
        }
        // If the user force-quit the app, don't silently start a new multi-GB transfer.
        if restoring && !missing.isEmpty { throw URLError(.cancelled) }
        let required = missing.reduce(Int64(0)) { $0 + $1.size }
        if required > 0,
           let available = try? stage.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, available < required {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        // Enqueue the weights first and hand off every file before the app can suspend.
        for file in missing.sorted(by: { $0.size > $1.size }) {
            enqueue(file, for: job, using: session)
        }
        report(job, force: true)
        verifyIfReady(job)
    }

    private func enqueue(_ file: LocalModel.File, for job: Job, using session: URLSession) {
        let task = session.downloadTask(with: job.model.remoteURL(for: file))
        task.taskDescription = job.id + "/" + file.name
        task.countOfBytesClientExpectsToReceive = file.size
        job.tasks[file.name] = task
        task.resume()
    }

    private func transfer(_ task: URLSessionTask) -> (Job, LocalModel.File)? {
        guard let parts = task.taskDescription?.split(separator: "/"), parts.count == 2,
              let job = jobs.values.first(where: { $0.id == parts[0] }),
              let file = job.model.files.first(where: { $0.name == parts[1] }) else { return nil }
        return (job, file)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let (job, file) = transfer(downloadTask) else { return }
        job.bytes[file.name] = min(file.size, totalBytesWritten)
        report(job)
    }

    private func report(_ job: Job, force: Bool = false) {
        let bytes = job.bytes.values.reduce(0, +)
        guard force || bytes - job.lastReport >= 512 * 1024 else { return }
        job.lastReport = bytes
        owner.update(job.model, bytes: bytes)
        #if os(iOS)
        job.activity?.update(bytes, checking: job.verification != nil)
        #endif
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let (job, file) = transfer(downloadTask) else { return }
        guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else {
            fail(job, URLError(.badServerResponse))
            return
        }
        do {
            guard try location.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(file.size)
            else { throw AIError.invalidModel }
            let destination = job.model.stagingDirectory.appending(path: file.name)
            // URLSession deletes its temporary file as soon as this callback returns.
            try FileManager.default.moveItem(at: location, to: destination)
            job.bytes[file.name] = file.size
            job.tasks[file.name] = nil
            report(job, force: true)
            verifyIfReady(job)
        } catch { fail(job, error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let (job, file) = transfer(task) else { return }
        #if os(iOS)
        if session === self.session, task.countOfBytesReceived <= 0,
           let failure = error as? URLError, failure.code == .unknown {
            enqueue(file, for: job, using: directSession)
            return
        }
        #endif
        fail(job, error)
    }

    private func verifyIfReady(_ job: Job) {
        let model = job.model
        guard job.verification == nil, job.tasks.isEmpty,
              model.files.allSatisfy({ job.bytes[$0.name] == $0.size }) else { return }
        #if os(iOS)
        // Allow one automatic verification retry. If it is interrupted again,
        // keep the staged files for a manual retry without looping on launch.
        if job.isRestored { UserDefaults.standard.removeObject(forKey: key(model)) }
        #endif
        job.verification = Task {
            for file in model.files {
                let url = model.stagingDirectory.appending(path: file.name)
                let worker = Task.detached(priority: .utility) { try file.verify(url) }
                do {
                    try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                } catch {
                    guard jobs[model] === job else { return }
                    try? FileManager.default.removeItem(at: url)
                    fail(job, error)
                    return
                }
                guard jobs[model] === job else { return }
            }
            do {
                try model.installVerifiedFiles()
                finish(job, success: true)
            } catch { fail(job, error) }
        }
        report(job, force: true)
    }

    func cancel(_ model: LocalModel) {
        guard let job = jobs[model] else { return }
        finish(job, success: false)
        try? FileManager.default.removeItem(at: model.stagingDirectory)
    }

    private func fail(_ job: Job, _ error: Error) {
        let message: String
        switch error {
        case CocoaError.fileWriteOutOfSpace:
            message = AppLocalization.text("Not enough free storage to download the model.")
        case URLError.cannotWriteToFile, URLError.cannotCreateFile, URLError.cannotMoveFile:
            message = AppLocalization.text("Couldn’t save the downloaded model on this device.")
        case URLError.unknown:
            message = AppLocalization.text("The system couldn’t start the download. Tap Download to retry.")
        case URLError.badServerResponse:
            message = AppLocalization.text("The model server rejected the download. Try again later.")
        case URLError.cancelled, URLError.backgroundSessionWasDisconnected:
            message = AppLocalization.text("The download was interrupted. Tap Download to retry.")
        case URLError.notConnectedToInternet, URLError.networkConnectionLost, URLError.timedOut:
            message = AppLocalization.text("The network connection was interrupted. Tap Download to retry.")
        case let failure as AIError:
            message = failure.localizedDescription
        default:
            message = AppLocalization.message(for: error)
        }
        finish(job, success: false, failure: message)
    }

    private func finish(_ job: Job, success: Bool, failure: String? = nil) {
        let model = job.model
        guard jobs[model] === job else { return }
        jobs[model] = nil
        job.verification?.cancel()
        for task in job.tasks.values { task.cancel() }
        #if os(iOS)
        UserDefaults.standard.removeObject(forKey: key(model))
        job.activity?.finish(success: success)
        #endif
        owner.finish(model, failure: failure, installed: success)
        finishEventsIfReady()
    }
}
