import CoreServices
import Darwin
import Dispatch
import VesperCore

public struct FSEventBatch: Sendable, Equatable {
    public static let rescanFlagsMask: UInt32 =
        UInt32(kFSEventStreamEventFlagMustScanSubDirs)
        | UInt32(kFSEventStreamEventFlagUserDropped)
        | UInt32(kFSEventStreamEventFlagKernelDropped)
        | UInt32(kFSEventStreamEventFlagEventIdsWrapped)
        | UInt32(kFSEventStreamEventFlagHistoryDone)
        | UInt32(kFSEventStreamEventFlagRootChanged)
        | UInt32(kFSEventStreamEventFlagMount)
        | UInt32(kFSEventStreamEventFlagUnmount)

    public let paths: [String]
    public let flags: [UInt32]

    public init(paths: [String], flags: [UInt32]) {
        self.paths = paths
        self.flags = flags
    }
}

public enum VnodeEvent: Sendable, Equatable {
    case write
    case delete
    case rename
    case attrib
    case revoke
}

public enum DirectoryWatcher {
    public static func canonicalPath(of path: String) -> String {
        let normalized = ExplorerState.normalizePath(path)
        guard !normalized.isEmpty else { return normalized }
        // SAFETY: realpath(path, nil) returns a malloc-allocated NUL-terminated buffer owned by the caller.
        guard let resolved = realpath(normalized, nil) else {
            return normalized
        }
        defer { free(resolved) }
        return ExplorerState.normalizePath(String(cString: resolved))
    }

    private final class FSEventContextBox: Sendable {
        let continuation: AsyncStream<FSEventBatch>.Continuation

        init(_ continuation: AsyncStream<FSEventBatch>.Continuation) {
            self.continuation = continuation
        }
    }

    public static func watchFSEvents(
        paths: [String],
        latency: CFTimeInterval = 0.05
    ) -> AsyncStream<FSEventBatch> {
        AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            guard !paths.isEmpty else {
                continuation.finish()
                return
            }

            let box = FSEventContextBox(continuation)
            let unmanaged = Unmanaged.passRetained(box)

            var context = FSEventStreamContext(
                version: 0,
                info: unmanaged.toOpaque(),
                retain: nil,
                release: { ptr in
                    guard let ptr else { return }
                    Unmanaged<FSEventContextBox>.fromOpaque(ptr).release()
                },
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
                guard let info else { return }
                let contextBox = Unmanaged<FSEventContextBox>.fromOpaque(info).takeUnretainedValue()
                let cfPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                let count = min(numEvents, CFArrayGetCount(cfPaths))
                guard count > 0 else { return }

                var pathsOut: [String] = []
                var flagsOut: [UInt32] = []
                pathsOut.reserveCapacity(count)
                flagsOut.reserveCapacity(count)

                for index in 0..<count {
                    if let rawStr = CFArrayGetValueAtIndex(cfPaths, index) {
                        let path = Unmanaged<CFString>.fromOpaque(rawStr).takeUnretainedValue() as String
                        pathsOut.append(path)
                        flagsOut.append(eventFlags[index])
                    }
                }

                if !pathsOut.isEmpty {
                    contextBox.continuation.yield(FSEventBatch(paths: pathsOut, flags: flagsOut))
                }
            }

            var createFlags: FSEventStreamCreateFlags = 0
            createFlags |= FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)
            createFlags |= FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)
            createFlags |= FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)

            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault,
                callback,
                &context,
                paths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency,
                createFlags
            ) else {
                unmanaged.release()
                continuation.finish()
                return
            }

            let queue = DispatchQueue(label: "vesper.fs.fsevents", qos: .userInitiated)
            FSEventStreamSetDispatchQueue(stream, queue)

            guard FSEventStreamStart(stream) else {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                continuation.finish()
                return
            }

            // SAFETY: streamRef is exclusively owned by this stream lifecycle and torn down once in onTermination.
            nonisolated(unsafe) let streamRef = stream
            continuation.onTermination = { @Sendable _ in
                FSEventStreamStop(streamRef)
                FSEventStreamInvalidate(streamRef)
                FSEventStreamRelease(streamRef)
            }
        }
    }

    public static func watchVnode(path: String) throws(ErrnoError) -> AsyncStream<VnodeEvent> {
        var fd: Int32 = -1
        while true {
            fd = open(path, O_EVTONLY | O_CLOEXEC)
            if fd >= 0 { break }
            let err = errno
            if err == EINTR { continue }
            throw ErrnoError(err)
        }

        let watchedFD = fd
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            let queue = DispatchQueue(label: "vesper.fs.vnode", qos: .userInitiated)
            let mask: DispatchSource.FileSystemEvent = [.write, .delete, .rename, .attrib, .revoke]
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: watchedFD,
                eventMask: mask,
                queue: queue
            )

            source.setEventHandler {
                let flags = source.data
                if flags.contains(.write) { continuation.yield(.write) }
                if flags.contains(.delete) { continuation.yield(.delete) }
                if flags.contains(.rename) { continuation.yield(.rename) }
                if flags.contains(.attrib) { continuation.yield(.attrib) }
                if flags.contains(.revoke) { continuation.yield(.revoke) }
            }

            source.setCancelHandler {
                close(watchedFD)
            }

            source.resume()

            // Assign onTermination after resume so immediate cancellation cleanly invokes setCancelHandler and closes watchedFD.
            continuation.onTermination = { @Sendable _ in
                source.cancel()
            }
        }
    }
}
