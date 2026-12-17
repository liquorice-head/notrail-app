#if os(macOS)
import AVFoundation
import CoreAudio
import Foundation
import Synchronization

enum MacCallSignal: Equatable, Sendable {
    case waiting, receiving, silent, unavailable

    static func status(elapsed: TimeInterval, frameAge: TimeInterval?, signalAge: TimeInterval?,
                       outputAvailable: Bool) -> Self {
        guard outputAvailable else { return .unavailable }
        guard let frameAge else { return elapsed < 3 ? .waiting : .unavailable }
        guard frameAge < 3 else { return .unavailable }
        guard let signalAge else { return elapsed < 10 ? .waiting : .silent }
        return signalAge < 10 ? .receiving : .silent
    }
}

/// Records the microphone and only the outgoing audio of explicitly selected Core Audio process objects.
@MainActor
final class MacCallAudioCapture {
    enum Failure: LocalizedError {
        case alreadyRecording
        case noProcesses
        case unsupportedOutputFormat
        case noOutputFrames
        case outputChanged
        case coreAudio(String, OSStatus)
        case couldNotMix

        var errorDescription: String? {
            switch self {
            case .alreadyRecording: "A call is already recording."
            case .noProcesses: "The call’s audio is no longer available."
            case .unsupportedOutputFormat: "This call’s audio format isn’t supported."
            case .noOutputFrames: "The call didn’t provide audio. Check System Audio Recording permissions."
            case .outputChanged: "The call’s audio changed while recording."
            case .coreAudio(let operation, let status): "Couldn’t \(operation) (Core Audio \(status))."
            case .couldNotMix: "Couldn’t combine the microphone and call audio."
            }
        }
    }

    private var microphone: Recorder?
    private var microphoneStartedAt: UInt64 = 0
    private var callOutput: CallProcessTap?
    private var outputStartTask: Task<CallProcessTap, Error>?
    private var isStarting = false
    private var isFinalizing = false
    private var cancelPendingStart = false
    private(set) var recoveryURL: URL?

    private var recovery: MeetingRecovery?
    private var monitoring: Task<Void, Never>?
    private var outputAvailable = true
    private var connectedAt: TimeInterval = 0

    var isMicrophoneRecording: Bool { microphone?.isRecording == true }

    var callSignal: MacCallSignal {
        guard let callOutput else { return .unavailable }
        return callOutput.status(elapsed: ProcessInfo.processInfo.systemUptime - connectedAt,
                                 outputAvailable: outputAvailable)
    }

    func start(candidate: MacCallCandidate, recovery: MeetingRecovery,
               onFailure: @escaping @MainActor @Sendable () -> Void) async throws {
        guard !isStarting, !isFinalizing, microphone == nil, recoveryURL == nil else {
            throw Failure.alreadyRecording
        }
        guard !candidate.outputProcessIDs.isEmpty else { throw Failure.noProcesses }
        isStarting = true
        cancelPendingStart = false
        defer { isStarting = false }

        let mic = Recorder()
        try await mic.start(at: recovery.microphoneURL, onFailure: onFailure)
        let startedAt = mach_absolute_time()
        microphone = mic
        do {
            if cancelPendingStart { throw CancellationError() }
            let task = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let processIDs = MacCallDetection.approvedOutputProcesses(for: candidate)
                guard !processIDs.isEmpty else { throw Failure.noProcesses }
                try Task.checkCancellation()
                let output = try CallProcessTap(processes: processIDs, url: recovery.remoteURL)
                if Task.isCancelled {
                    output.discard()
                    throw CancellationError()
                }
                return output
            }
            outputStartTask = task
            defer { outputStartTask = nil }
            let output = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            do {
                try Task.checkCancellation()
                if cancelPendingStart { throw CancellationError() }
                guard mic.isRecording else { throw Failure.couldNotMix }
                let estimate = mach_absolute_time()
                try recovery.setTiming(microphone: startedAt, remote: output.firstStamp ?? estimate)
                self.recovery = recovery
                connectedAt = ProcessInfo.processInfo.systemUptime
                outputAvailable = true
                monitoring = Task { [weak self] in
                    var timingSaved = false
                    while !Task.isCancelled {
                        let available = await Task.detached(priority: .utility) {
                            let active = MacCallDetection.approvedOutputProcesses(for: candidate)
                            return Set(output.processes).isSubset(of: active)
                        }.value
                        guard !Task.isCancelled, self != nil else { return }
                        self?.outputAvailable = available
                        if !timingSaved, let stamp = output.firstStamp {
                            do {
                                try recovery.setTiming(microphone: startedAt, remote: stamp)
                                timingSaved = true
                            } catch {
                                // The finalization path retries before publishing the mix.
                            }
                        }
                        do { try await Task.sleep(for: .seconds(2)) }
                        catch { return }
                    }
                }
                microphoneStartedAt = startedAt
                callOutput = output
            } catch {
                let _ = await Task.detached { output.discard() }.value
                throw error
            }
        } catch {
            mic.clear()
            microphone = nil
            throw error
        }
    }

    func stop() async throws -> URL {
        guard !isStarting, !isFinalizing, let mic = microphone, let output = callOutput, let recovery else {
            throw Failure.couldNotMix
        }
        monitoring?.cancel()
        monitoring = nil
        isFinalizing = true
        defer { isFinalizing = false }
        microphone = nil
        callOutput = nil
        mic.stop()
        let micStart = microphoneStartedAt
        guard let localURL = mic.file else {
            _ = await Task.detached { try? output.finish() }.value
            throw Failure.couldNotMix
        }
        recoveryURL = localURL
        let mixedURL = try await Task.detached(priority: .userInitiated) {
            let remoteStart = try output.finish()
            try recovery.setTiming(microphone: micStart, remote: remoteStart)
            _ = try Self.mix(microphone: localURL, microphoneStart: micStart, remote: output.url,
                             remoteStart: remoteStart, destination: recovery.partialURL)
            return try recovery.commitAudio()
        }.value
        recoveryURL = nil
        return mixedURL
    }

    func microphoneLevel() -> CGFloat { microphone?.level() ?? 0 }
    func callLevel() -> CGFloat { callSignal == .receiving ? CGFloat(callOutput?.level ?? 0) : 0 }
    func level() -> CGFloat { max(microphoneLevel(), callLevel()) }

    /// Transfer a finalized microphone take to the caller after an output or mix failure.
    func takeRecoveryURL() -> URL? {
        defer { recoveryURL = nil }
        return recoveryURL
    }

    func cancel() {
        guard !isFinalizing else { return }
        monitoring?.cancel()
        monitoring = nil
        cancelPendingStart = isStarting
        outputStartTask?.cancel()
        microphone?.clear()
        microphone = nil
        if let output = callOutput { Task.detached { output.discard() } }
        callOutput = nil
        // Only MeetingRecovery.discard() may remove finalized source files.
        recoveryURL = nil
    }

    /// Render a local mono AAC file using the native rates of both inputs and their common host clock.
    nonisolated static func mix(microphone: URL, microphoneStart: UInt64, remote: URL, remoteStart: UInt64,
                                destination: URL? = nil) throws -> URL {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096),
              let channel = buffer.floatChannelData?[0] else {
            throw Failure.couldNotMix
        }
        let firstStart = min(microphoneStart, remoteStart)
        let inputs = try [(microphone, microphoneStart), (remote, remoteStart)].map { url, start in
            let offset = AVAudioTime.seconds(forHostTime: start - firstStart)
            let firstFrame = Int64((offset * format.sampleRate).rounded())
            return try CallAudioMixTrack(url: url, format: format, firstFrame: firstFrame, capacity: buffer.frameCapacity)
        }
        let frameCount = inputs.map(\.endFrame).max() ?? 0
        let destination = destination ?? URL.temporaryDirectory.appending(component: UUID().uuidString).appendingPathExtension("m4a")
        do {
            let output = try AVAudioFile(forWriting: destination, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ])
            var position: Int64 = 0
            while position < frameCount {
                let count = Int(min(Int64(buffer.frameCapacity), frameCount - position))
                memset(channel, 0, count * MemoryLayout<Float>.size)
                for input in inputs {
                    try input.mix(into: channel, startingAt: position, count: count)
                }
                buffer.frameLength = AVAudioFrameCount(count)
                try output.write(from: buffer)
                position += Int64(count)
            }
            output.close()
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}

/// Resamples one decoded mono track without attaching any live audio devices.
private final class CallAudioMixTrack: @unchecked Sendable {
    let endFrame: Int64
    private let firstFrame: Int64
    private let file: AVAudioFile
    private let sourceEndFrame: AVAudioFramePosition
    private let output: AVAudioPCMBuffer
    private let input: AVAudioPCMBuffer?
    private let converter: AVAudioConverter?
    private var readFailure: Error?

    init(url: URL, format: AVAudioFormat, firstFrame: Int64, capacity: AVAudioFrameCount) throws {
        self.file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.firstFrame = firstFrame
        let source = file.processingFormat
        guard source.channelCount == 1, source.sampleRate > 0,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw MacCallAudioCapture.Failure.couldNotMix
        }
        self.output = output
        sourceEndFrame = file.length
        let duration = Double(sourceEndFrame) / source.sampleRate
        endFrame = firstFrame + Int64((duration * format.sampleRate).rounded())
        if source.sampleRate == format.sampleRate {
            converter = nil
            input = nil
        } else {
            guard let converter = AVAudioConverter(from: source, to: format),
                  let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: capacity) else {
                throw MacCallAudioCapture.Failure.couldNotMix
            }
            converter.primeMethod = .none
            self.converter = converter
            self.input = input
        }
    }

    func mix(into destination: UnsafeMutablePointer<Float>, startingAt position: Int64, count: Int) throws {
        let start = max(position, firstFrame)
        let end = min(position + Int64(count), endFrame)
        guard start < end else { return }
        let required = AVAudioFrameCount(end - start)
        let offset = Int(start - position)

        if let converter, let input {
            // A slice has its own advertised capacity so the converter never emits frames past it.
            guard let slice = AVAudioPCMBuffer(pcmFormat: output.format, frameCapacity: required) else {
                throw MacCallAudioCapture.Failure.couldNotMix
            }
            var conversionError: NSError?
            let status = converter.convert(to: slice, error: &conversionError) { [self] packets, inputStatus in
                do {
                    let remaining = max(0, sourceEndFrame - file.framePosition)
                    let maximum = Int64(min(input.frameCapacity, packets))
                    let requested = AVAudioFrameCount(min(remaining, maximum))
                    guard requested > 0 else {
                        inputStatus.pointee = remaining == 0 ? .endOfStream : .noDataNow
                        return nil
                    }
                    try file.read(into: input, frameCount: requested)
                    inputStatus.pointee = input.frameLength == 0 ? .endOfStream : .haveData
                    return input.frameLength == 0 ? nil : input
                } catch {
                    readFailure = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
            }
            if let readFailure { throw readFailure }
            if let conversionError { throw conversionError }
            if status == .error || status == .inputRanDry { throw MacCallAudioCapture.Failure.couldNotMix }
            try add(slice, to: destination.advanced(by: offset))
        } else {
            try file.read(into: output, frameCount: required)
            try add(output, to: destination.advanced(by: offset))
        }
    }

    private func add(_ buffer: AVAudioPCMBuffer, to destination: UnsafeMutablePointer<Float>) throws {
        guard let samples = buffer.floatChannelData?[0] else { throw MacCallAudioCapture.Failure.couldNotMix }
        for frame in 0..<Int(buffer.frameLength) {
            destination[frame] += samples[frame] * 0.5
        }
    }
}

/// Owns HAL resources. Creation and teardown run away from the main actor, and each owner tears down once.
private final class CallProcessTap: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var isRunning = false
    private var writer: CallTapWriter?
    let url: URL
    let processes: [AudioObjectID]
    var firstStamp: UInt64? { writer?.firstStamp }

    func status(elapsed: TimeInterval, outputAvailable: Bool) -> MacCallSignal {
        writer?.status(elapsed: elapsed, outputAvailable: outputAvailable) ?? .unavailable
    }

    var level: Float { writer?.level ?? 0 }

    init(processes: [AudioObjectID], url: URL) throws {
        self.url = url
        self.processes = processes
        do {
            let description = CATapDescription()
            description.name = "Notrail Meeting Audio"
            description.processes = processes.map { $0 }
            description.isPrivate = true
            description.isExclusive = false
            description.isMixdown = true
            description.isMono = true
            description.muteBehavior = .unmuted

            try check(AudioHardwareCreateProcessTap(description, &tapID), "create a process audio tap")
            let tapUID = try readTapUID()

            var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format), "read the process audio format")
            guard format.mFormatID == kAudioFormatLinearPCM, format.mChannelsPerFrame == 1,
                  format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBytesPerFrame == MemoryLayout<Float>.size, format.mSampleRate > 0 else {
                throw MacCallAudioCapture.Failure.unsupportedOutputFormat
            }
            let writer = try CallTapWriter(url: url, rate: format.mSampleRate)
            self.writer = writer

            let configuration: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Notrail Meeting Input",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try check(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &deviceID),
                      "create a private call input")
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, deviceID, nil) { now, input, time, _, _ in
                let time = time.pointee
                let now = now.pointee
                let stamp = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : now.mHostTime
                writer.enqueue(input, at: stamp == 0 ? mach_absolute_time() : stamp)
            }, "read outgoing call audio")
            try check(AudioDeviceStart(deviceID, ioProc), "start outgoing call audio")
            isRunning = true
        } catch {
            discard()
            throw error
        }
    }

    func finish() throws -> UInt64 {
        closeDevice()
        guard let start = try writer?.finish(), writer?.hadSignal == true else { throw MacCallAudioCapture.Failure.noOutputFrames }
        return start
    }

    func discard() {
        closeDevice()
        _ = try? writer?.finish()
        try? FileManager.default.removeItem(at: url)
    }

    private func closeDevice() {
        if isRunning { AudioDeviceStop(deviceID, ioProc) }
        isRunning = false
        if let ioProc { AudioDeviceDestroyIOProcID(deviceID, ioProc) }
        ioProc = nil
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        deviceID = kAudioObjectUnknown
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = kAudioObjectUnknown
    }

    private func readTapUID() throws -> String {
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyUID,
                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                  mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, $0)
        }
        try check(status, "read the process audio tap identifier")
        guard let value else { throw MacCallAudioCapture.Failure.noProcesses }
        return value.takeRetainedValue() as String
    }

    private func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw MacCallAudioCapture.Failure.coreAudio(operation, status) }
    }

    deinit {
        closeDevice()
    }
}

/// A bounded single-producer single-consumer ring. The HAL callback copies a mono buffer into
/// preallocated storage and signals the writer. PCM I/O and gap recovery run on a separate queue.
private final class CallTapWriter: @unchecked Sendable {
    private struct Slice {
        var frames = 0
        var hostTime: UInt64 = 0
    }

    private static let slots = 24
    private static let framesPerSlot = 8_192
    private let samples = UnsafeMutablePointer<Float>.allocate(capacity: slots * framesPerSlot)
    private let slices = UnsafeMutablePointer<Slice>.allocate(capacity: slots)
    private let readIndex = Atomic<Int>(0)
    private let writeIndex = Atomic<Int>(0)
    private let invalidLayout = Atomic<Bool>(false)
    private let levelBits = Atomic<UInt32>(0)
    private let firstFrame = Atomic<UInt64>(0)
    private let latestFrame = Atomic<UInt64>(0)
    private let latestSignal = Atomic<UInt64>(0)
    private let nonSilent = Atomic<Bool>(false)
    private let failed = Atomic<Bool>(false)

    var firstStamp: UInt64? {
        let stamp = firstFrame.load(ordering: .relaxed)
        return stamp == 0 ? nil : stamp
    }
    var hadSignal: Bool { nonSilent.load(ordering: .relaxed) }

    func status(elapsed: TimeInterval, outputAvailable: Bool) -> MacCallSignal {
        let now = mach_absolute_time()
        func age(_ stamp: UInt64) -> TimeInterval? {
            stamp == 0 ? nil : AVAudioTime.seconds(forHostTime: now - min(now, stamp))
        }
        return .status(elapsed: elapsed, frameAge: age(latestFrame.load(ordering: .relaxed)),
                       signalAge: age(latestSignal.load(ordering: .relaxed)),
                       outputAvailable: outputAvailable && !failed.load(ordering: .relaxed)
                           && !invalidLayout.load(ordering: .relaxed))
    }
    private let queue = DispatchQueue(label: "app.notrail.call-audio.writer", qos: .userInitiated)
    private let source: DispatchSourceUserDataAdd
    private let buffer: AVAudioPCMBuffer
    private var file: AVAudioFile?
    private var initialHostTime: UInt64?
    private var framesWritten: Int64 = 0
    private var writeError: Error?

    var level: Float { Float(bitPattern: levelBits.load(ordering: .relaxed)) }

    init(url: URL, rate: Double) throws {
        slices.initialize(repeating: Slice(), count: Self.slots)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.framesPerSlot)) else {
            samples.deallocate()
            slices.deinitialize(count: Self.slots)
            slices.deallocate()
            throw MacCallAudioCapture.Failure.unsupportedOutputFormat
        }
        do {
            self.file = try AVAudioFile(forWriting: url, settings: format.settings)
        } catch {
            samples.deallocate()
            slices.deinitialize(count: Self.slots)
            slices.deallocate()
            throw error
        }
        self.buffer = buffer
        source = DispatchSource.makeUserDataAddSource(queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.resume()
    }

    func enqueue(_ input: UnsafePointer<AudioBufferList>, at hostTime: UInt64) {
        guard input.pointee.mNumberBuffers != 0 else { return }
        let mono = input.pointee.mBuffers
        guard let data = mono.mData, mono.mDataByteSize > 0 else { return }
        let bytes = Int(mono.mDataByteSize)
        let sampleSize = MemoryLayout<Float>.size
        let frames = bytes / sampleSize
        guard input.pointee.mNumberBuffers == 1, mono.mNumberChannels == 1,
              bytes.isMultiple(of: sampleSize), frames <= Self.framesPerSlot else {
            invalidLayout.store(true, ordering: .relaxed)
            return
        }
        let write = writeIndex.load(ordering: .relaxed)
        let next = (write + 1) % Self.slots
        guard next != readIndex.load(ordering: .acquiring) else { return }
        memcpy(samples.advanced(by: write * Self.framesPerSlot), data, Int(mono.mDataByteSize))
        slices[write] = Slice(frames: frames, hostTime: hostTime)
        writeIndex.store(next, ordering: .releasing)
        source.add(data: 1)
    }

    func finish() throws -> UInt64? {
        try queue.sync {
            defer { file = nil }
            drain()
            source.cancel()
            if let writeError { throw writeError }
            guard !invalidLayout.load(ordering: .relaxed) else { throw MacCallAudioCapture.Failure.outputChanged }
            return initialHostTime
        }
    }

    private func drain() {
        var read = readIndex.load(ordering: .relaxed)
        while read != writeIndex.load(ordering: .acquiring) {
            let slice = slices[read]
            if writeError == nil, let file {
                do { try write(slice, at: read, to: file) }
                catch { writeError = error; failed.store(true, ordering: .relaxed) }
            }
            read = (read + 1) % Self.slots
            readIndex.store(read, ordering: .releasing)
        }
    }

    private func write(_ slice: Slice, at index: Int, to file: AVAudioFile) throws {
        guard let channel = buffer.floatChannelData?[0] else { throw MacCallAudioCapture.Failure.outputChanged }
        let start = initialHostTime ?? slice.hostTime
        if initialHostTime == nil { firstFrame.store(start, ordering: .relaxed) }
        initialHostTime = start
        if start != 0, slice.hostTime > start {
            let elapsed = AVAudioTime.seconds(forHostTime: slice.hostTime - start)
            let target = Int64((elapsed * buffer.format.sampleRate).rounded())
            // Keep the file aligned if frames were dropped or the source temporarily paused.
            if target - framesWritten >= Int64(slice.frames * 2) {
                try writeSilence(frames: target - framesWritten, to: file, channel: channel)
            }
        }

        memcpy(channel, samples.advanced(by: index * Self.framesPerSlot), slice.frames * MemoryLayout<Float>.size)
        var squareSum: Float = 0
        for index in 0..<slice.frames { squareSum += channel[index] * channel[index] }
        let rms = sqrt(squareSum / Float(slice.frames))
        levelBits.store(min(1, rms * 3).bitPattern, ordering: .relaxed)
        buffer.frameLength = AVAudioFrameCount(slice.frames)
        try file.write(from: buffer)
        framesWritten += Int64(slice.frames)
        let now = mach_absolute_time()
        latestFrame.store(now, ordering: .relaxed)
        // Keep even very quiet recordings. Use a separate -80 dBFS floor
        // for the UI so digital noise cannot hide a missing voice.
        if rms > 0 { nonSilent.store(true, ordering: .relaxed) }
        if rms >= 0.0001 { latestSignal.store(now, ordering: .relaxed) }
    }

    private func writeSilence(frames: Int64, to file: AVAudioFile, channel: UnsafeMutablePointer<Float>) throws {
        var remaining = frames
        while remaining > 0 {
            let count = Int(min(remaining, Int64(Self.framesPerSlot)))
            memset(channel, 0, count * MemoryLayout<Float>.size)
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
            framesWritten += Int64(count)
            remaining -= Int64(count)
        }
    }

    deinit {
        source.cancel()
        samples.deallocate()
        slices.deinitialize(count: Self.slots)
        slices.deallocate()
    }
}
#endif
