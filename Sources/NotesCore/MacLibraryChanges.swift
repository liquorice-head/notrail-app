#if os(macOS)
import Darwin
import Dispatch
import Foundation

/// Atomic record writes replace directory entries, including writes from other processes.
public final class MacLibraryChanges {
    private let sources: [any DispatchSourceFileSystemObject]

    public init(disk: LibraryDisk, changed: @escaping @MainActor @Sendable () -> Void) {
        sources = disk.cloudItemDirectories.compactMap { directory in
            let descriptor = open(directory.path, O_EVTONLY | O_CLOEXEC)
            guard descriptor >= 0 else { return nil }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                                   eventMask: .write, queue: .main)
            source.setEventHandler { Task { @MainActor in changed() } }
            source.setCancelHandler { close(descriptor) }
            source.activate()
            return source
        }
    }

    deinit {
        for source in sources { source.cancel() }
    }
}
#endif
