#if os(macOS)
import CoreAudio
import Foundation

enum MacCallService: Equatable, Sendable {
    case zoom
    case slack
    case teams, faceTime, telegram, discord
    case browser
}

struct MacCallCandidate: Equatable, Identifiable, Sendable {
    let id: String
    let service: MacCallService
    let applicationName: String
    let outputProcessIDs: [AudioObjectID]
}

struct MacCallProcessActivity: Sendable {
    let audioObjectID: AudioObjectID
    let bundleID: String
    let hasInput: Bool
    let hasOutput: Bool
}

enum MacCallActivity {
    private struct Application {
        let id: String
        let name: String
        let service: MacCallService

        func includes(bundleID: String) -> Bool {
            bundleID == id || bundleID.hasPrefix(id + ".")
        }
    }

    // Keep specific bundle families ahead of their parent, such as Chrome Beta.
    private static let applications: [Application] = [
        .init(id: "us.zoom.xos", name: "Zoom", service: .zoom),
        .init(id: "com.tinyspeck.slackmacgap", name: "Slack", service: .slack),
        .init(id: "com.microsoft.teams2", name: "Microsoft Teams", service: .teams),
        .init(id: "com.microsoft.teams", name: "Microsoft Teams", service: .teams),
        .init(id: "com.apple.facetime", name: "FaceTime", service: .faceTime),
        .init(id: "ru.keepcoder.telegram", name: "Telegram", service: .telegram),
        .init(id: "org.telegram.desktop", name: "Telegram Desktop", service: .telegram),
        .init(id: "com.hnc.discord", name: "Discord", service: .discord),
        .init(id: "com.google.chrome.beta", name: "Chrome Beta", service: .browser),
        .init(id: "com.google.chrome.canary", name: "Chrome Canary", service: .browser),
        .init(id: "com.google.chrome", name: "Chrome", service: .browser),
        .init(id: "com.apple.safari", name: "Safari", service: .browser),
        .init(id: "com.microsoft.edgemac", name: "Microsoft Edge", service: .browser),
        .init(id: "org.mozilla.firefox", name: "Firefox", service: .browser),
        .init(id: "com.brave.browser", name: "Brave", service: .browser)
    ]

    static func isRecognized(_ bundleID: String) -> Bool {
        application(for: bundleID) != nil
    }

    static func matches(bundleID: String, candidate: MacCallCandidate) -> Bool {
        guard let app = application(for: bundleID) else { return false }
        return app.id == candidate.id && app.service == candidate.service
    }

    static func candidates(from processes: [MacCallProcessActivity]) -> [MacCallCandidate] {
        var appProcesses: [String: [MacCallProcessActivity]] = [:]
        for process in processes {
            guard let app = application(for: process.bundleID) else { continue }
            appProcesses[app.id, default: []].append(process)
        }

        return applications.compactMap { app in
            guard let processes = appProcesses[app.id], processes.contains(where: \.hasInput) else { return nil }
            let output = Set(processes.filter(\.hasOutput).map(\.audioObjectID)).sorted()
            guard !output.isEmpty else { return nil }
            return MacCallCandidate(id: app.id, service: app.service, applicationName: app.name, outputProcessIDs: output)
        }
    }

    private static func application(for bundleID: String) -> Application? {
        let normalized = bundleID.lowercased()
        return applications.first { $0.includes(bundleID: normalized) }
    }
}

struct MacCallSuggestionTracker {
    private struct Activity {
        let firstSeen: TimeInterval
        var lastSeen: TimeInterval
        var didSuggest = false
    }

    private let minimumActivity: TimeInterval
    private let inactiveBeforeRearming: TimeInterval
    private var activity: [String: Activity] = [:]

    init(minimumActivity: TimeInterval = 3, inactiveBeforeRearming: TimeInterval = 8) {
        self.minimumActivity = minimumActivity
        self.inactiveBeforeRearming = inactiveBeforeRearming
    }

    mutating func retry(_ id: String) {
        activity[id] = nil
    }

    mutating func suggestions(for active: [MacCallCandidate], uptime: TimeInterval,
                              canSuggest: Bool = true) -> [MacCallCandidate] {
        activity = activity.filter { uptime - $0.value.lastSeen < inactiveBeforeRearming }
        let activeIDs = Set(active.map(\.id))
        // An interruption before the first suggestion restarts the debounce. After
        // suggesting, allow short mute/route changes without prompting again.
        activity = activity.filter { activeIDs.contains($0.key) || $0.value.didSuggest }
        return active.compactMap { candidate in
            var entry = activity[candidate.id] ?? Activity(firstSeen: uptime, lastSeen: uptime)
            entry.lastSeen = uptime
            let shouldSuggest = canSuggest && !entry.didSuggest && uptime - entry.firstSeen >= minimumActivity
            if shouldSuggest { entry.didSuggest = true }
            activity[candidate.id] = entry
            return shouldSuggest ? candidate : nil
        }
    }
}

@MainActor
final class MacCallDetection {
    private var polling: Task<Void, Never>?
    private var tracker = MacCallSuggestionTracker()

    func retry(_ id: String) {
        tracker.retry(id)
    }

    func start(canSuggest: @escaping @MainActor () -> Bool = { true },
               onUpdate: @escaping @MainActor ([MacCallCandidate]) -> Void = { _ in },
               onCandidate: @escaping @MainActor (MacCallCandidate) -> Void) {
        guard polling == nil else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                let candidates = await Task.detached(priority: .utility) {
                    MacCallProcessReader.candidates()
                }.value
                guard let self, !Task.isCancelled else { return }
                onUpdate(candidates)
                guard !Task.isCancelled else { return }
                let suggestions = self.tracker.suggestions(for: candidates, uptime: ProcessInfo.processInfo.systemUptime,
                                                           canSuggest: canSuggest())
                for candidate in suggestions {
                    guard !Task.isCancelled else { return }
                    onCandidate(candidate)
                }
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    func stop() {
        polling?.cancel()
        polling = nil
        tracker = MacCallSuggestionTracker()
    }

    func currentCandidate(id: String) -> MacCallCandidate? {
        currentCandidates().first { $0.id == id }
    }

    nonisolated static func availableCalls() -> [MacCallCandidate] {
        MacCallProcessReader.candidates()
    }

    func currentCandidates() -> [MacCallCandidate] {
        Self.availableCalls()
    }

    nonisolated static func approvedOutputProcesses(for candidate: MacCallCandidate) -> [AudioObjectID] {
        MacCallProcessReader.approvedOutputProcesses(for: candidate)
    }
}

private enum MacCallProcessReader {
    static func candidates() -> [MacCallCandidate] {
        let processes = processObjectIDs().compactMap { process -> MacCallProcessActivity? in
            guard let bundleID = bundleIdentifier(process), MacCallActivity.isRecognized(bundleID) else { return nil }
            return MacCallProcessActivity(
                audioObjectID: process, bundleID: bundleID,
                hasInput: hasRunningStream(process, selector: kAudioProcessPropertyIsRunningInput),
                hasOutput: hasRunningStream(process, selector: kAudioProcessPropertyIsRunningOutput)
            )
        }
        return MacCallActivity.candidates(from: processes)
    }

    static func approvedOutputProcesses(for candidate: MacCallCandidate) -> [AudioObjectID] {
        // Permission dialogs can outlast the original audio process. Keep only the
        // selected process objects that still belong to the same application family.
        let approved = Set(candidate.outputProcessIDs).subtracting([kAudioObjectUnknown])
        return approved.sorted().filter { process in
            guard let bundleID = bundleIdentifier(process) else { return false }
            return MacCallActivity.matches(bundleID: bundleID, candidate: candidate)
                && hasRunningStream(process, selector: kAudioProcessPropertyIsRunningOutput)
        }
    }

    private static func processObjectIDs() -> [AudioObjectID] {
        var address = property(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr,
              size > 0, size % UInt32(MemoryLayout<AudioObjectID>.stride) == 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.stride
        var processes = Array(repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        let status = processes.withUnsafeMutableBufferPointer { storage in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, storage.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    private static func bundleIdentifier(_ process: AudioObjectID) -> String? {
        var address = property(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(process, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func hasRunningStream(_ process: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        var address = property(selector)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: running))
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    private static func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
#endif
