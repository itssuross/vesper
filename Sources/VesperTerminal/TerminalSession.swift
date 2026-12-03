import Darwin
import Dispatch
import Synchronization

public struct TerminalSessionError: Error, Sendable, Equatable {
    public let errno: Int32
    public let operation: String

    public init(errno: Int32, operation: String) {
        self.errno = errno
        self.operation = operation
    }
}

public final class TerminalSession: Sendable {
    private struct SessionState {
        var isActive: Bool = false
        var originalTermios: termios? = nil
        var originalInputFlags: Int32? = nil
    }

    private final class InputStreamGuard: Sendable {
        private struct State {
            var terminated: Bool = false
            var restoredFlags: Bool = false
        }

        enum ReadStep {
            case bytes([UInt8])
            case drained
            case retry
            case eof
            case stopped
        }

        private let fd: Int32
        private let addedNonBlock: Bool
        private let state = Mutex<State>(State())

        init(fd: Int32, addedNonBlock: Bool) {
            self.fd = fd
            self.addedNonBlock = addedNonBlock
        }

        func readChunk(into buf: inout [UInt8]) -> ReadStep {
            state.withLock { s in
                guard !s.terminated else { return .stopped }

                // Guard against blocking if O_NONBLOCK was cleared transiently before resume.
                let currentFlags = fcntl(fd, F_GETFL)
                if currentFlags >= 0 && (currentFlags & O_NONBLOCK) == 0 {
                    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                    let ready = poll(&pfd, 1, 0)
                    if ready < 0 {
                        if Darwin.errno == EINTR { return .retry }
                        s.terminated = true
                        return .eof
                    }
                    if ready == 0 {
                        return .drained
                    }
                    if (pfd.revents & Int16(POLLNVAL)) != 0 {
                        s.terminated = true
                        return .eof
                    }
                }

                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    return .bytes(Array(buf[0..<n]))
                } else if n == 0 {
                    s.terminated = true
                    return .eof
                } else {
                    let err = Darwin.errno
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return .drained
                    }
                    if err == EINTR {
                        return .retry
                    }
                    s.terminated = true
                    return .eof
                }
            }
        }

        func terminateAndRestoreFlags() {
            state.withLock { s in
                s.terminated = true
                if addedNonBlock && !s.restoredFlags {
                    s.restoredFlags = true
                    let currentFlags = fcntl(fd, F_GETFL)
                    if currentFlags >= 0 {
                        _ = fcntl(fd, F_SETFL, currentFlags & ~O_NONBLOCK)
                    }
                }
            }
        }
    }

    private final class SourceGroup: @unchecked Sendable {
        private let sources: [any DispatchSourceProtocol]

        init(_ sources: [any DispatchSourceProtocol]) {
            self.sources = sources
        }

        func cancelAll() {
            for source in sources {
                source.cancel()
            }
        }
    }

    private final class SignalController: @unchecked Sendable {
        private struct TSTPRegistration {
            let source: any DispatchSourceSignal
            let cancelled: DispatchGroup
        }

        private struct State {
            var isTerminated: Bool = false
            var tstp: TSTPRegistration?
        }

        private let queue: DispatchQueue
        private let continuation: AsyncStream<TerminalSignal>.Continuation
        private let fixedSources: [any DispatchSourceProtocol]
        private let state = Mutex<State>(State())

        init(
            queue: DispatchQueue,
            continuation: AsyncStream<TerminalSignal>.Continuation,
            fixedSources: [any DispatchSourceProtocol]
        ) {
            self.queue = queue
            self.continuation = continuation
            self.fixedSources = fixedSources
            attachTSTP()
        }

        func attachTSTP() {
            state.withLock { s in
                guard !s.isTerminated, s.tstp == nil else { return }
                s.tstp = Self.makeTSTPRegistration(queue: queue, continuation: continuation)
            }
        }

        // Unregisters EVFILT_SIGNAL(SIGTSTP) from kqueue before raise(SIGTSTP) so self-suspend
        // cannot queue a stale .suspend event that immediately re-suspends after SIGCONT.
        func detachTSTP() {
            let reg: TSTPRegistration? = state.withLock { s in
                let current = s.tstp
                s.tstp = nil
                return current
            }
            guard let reg else { return }
            reg.source.cancel()
            reg.cancelled.wait()
        }

        func terminate() {
            let tstpReg: TSTPRegistration? = state.withLock { s in
                guard !s.isTerminated else { return nil }
                s.isTerminated = true
                let current = s.tstp
                s.tstp = nil
                return current
            }
            for source in fixedSources {
                source.cancel()
            }
            tstpReg?.source.cancel()
        }

        private static func makeTSTPRegistration(
            queue: DispatchQueue,
            continuation: AsyncStream<TerminalSignal>.Continuation
        ) -> TSTPRegistration {
            let cancelled = DispatchGroup()
            cancelled.enter()
            let source = DispatchSource.makeSignalSource(signal: SIGTSTP, queue: queue)
            source.setEventHandler {
                continuation.yield(.suspend)
            }
            source.setCancelHandler {
                cancelled.leave()
            }
            source.resume()
            return TSTPRegistration(source: source, cancelled: cancelled)
        }
    }

    private static let signalControllers = Mutex<[ObjectIdentifier: SignalController]>([:])

    // Async-signal-safe crash teardown state; guarded by lock-free acquire/release on crashActive.
    private static let crashActive = Atomic<Bool>(false)
    private nonisolated(unsafe) static var crashSavedTermios = termios()
    private nonisolated(unsafe) static var crashSavedInputFlags: Int32 = -1
    private nonisolated(unsafe) static var crashInputFD: Int32 = -1
    private nonisolated(unsafe) static var crashOutputFD: Int32 = -1
    private nonisolated(unsafe) static var crashKittyGraphics: Bool = false
    private nonisolated(unsafe) static var crashKittyKeyboard: Bool = false

    private static let teardownAll: StaticString =
        "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[<u\u{1B}[?1000;1006l\u{1B}[?2004l\u{1B}[?25h\u{1B}[?1049l"
    private static let teardownKeyboardOnly: StaticString =
        "\u{1B}[<u\u{1B}[?1000;1006l\u{1B}[?2004l\u{1B}[?25h\u{1B}[?1049l"
    private static let teardownGraphicsOnly: StaticString =
        "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[?1000;1006l\u{1B}[?2004l\u{1B}[?25h\u{1B}[?1049l"
    private static let teardownStandard: StaticString =
        "\u{1B}[?1000;1006l\u{1B}[?2004l\u{1B}[?25h\u{1B}[?1049l"

    public let inputFD: Int32
    public let outputFD: Int32
    public let capabilities: TerminalCapabilities
    private let state = Mutex<SessionState>(SessionState())

    public init(
        inputFD: Int32 = STDIN_FILENO,
        outputFD: Int32 = STDOUT_FILENO,
        capabilities: TerminalCapabilities = .ghostty
    ) {
        self.inputFD = inputFD
        self.outputFD = outputFD
        self.capabilities = capabilities
    }

    deinit {
        restore()
    }

    public var isActive: Bool {
        state.withLock { $0.isActive }
    }

    public static func enableSequence(for capabilities: TerminalCapabilities) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(64)
        out.append(contentsOf: "\u{1B}[?1049h\u{1B}[?25l\u{1B}[?2004h\u{1B}[?1000;1006h".utf8)
        if capabilities.kittyKeyboard {
            out.append(contentsOf: "\u{1B}[>1u".utf8)
        }
        return out
    }

    public static func restoreSequence(for capabilities: TerminalCapabilities) -> [UInt8] {
        let staticSeq = staticTeardownSequence(
            kittyGraphics: capabilities.kittyGraphics,
            kittyKeyboard: capabilities.kittyKeyboard
        )
        return staticSeq.withUTF8Buffer { Array($0) }
    }

    public func enter() throws(TerminalSessionError) {
        try state.withLock { s throws(TerminalSessionError) in
            if s.isActive { return }

            var orig = termios()
            guard tcgetattr(inputFD, &orig) == 0 else {
                throw TerminalSessionError(errno: Darwin.errno, operation: "tcgetattr")
            }

            var raw = orig
            cfmakeraw(&raw)
            // Darwin <sys/termios.h>: VMIN = 16, VTIME = 17.
            // With O_NONBLOCK, VMIN = 1 returns EAGAIN when drained and 0 only on true EOF/hangup.
            raw.c_cc.16 = 1
            raw.c_cc.17 = 0

            guard tcsetattr(inputFD, TCSAFLUSH, &raw) == 0 else {
                throw TerminalSessionError(errno: Darwin.errno, operation: "tcsetattr")
            }

            let origFlags = fcntl(inputFD, F_GETFL)
            if origFlags >= 0 && (origFlags & O_NONBLOCK) == 0 {
                guard fcntl(inputFD, F_SETFL, origFlags | O_NONBLOCK) == 0 else {
                    let err = Darwin.errno
                    var rollback = orig
                    _ = tcsetattr(inputFD, TCSAFLUSH, &rollback)
                    throw TerminalSessionError(errno: err, operation: "fcntl")
                }
            }

            Self.crashSavedTermios = orig
            Self.crashSavedInputFlags = origFlags
            Self.crashInputFD = inputFD
            Self.crashOutputFD = outputFD
            Self.crashKittyGraphics = capabilities.kittyGraphics
            Self.crashKittyKeyboard = capabilities.kittyKeyboard
            Self.crashActive.store(true, ordering: .releasing)

            s.originalTermios = orig
            s.originalInputFlags = origFlags >= 0 ? origFlags : nil
            s.isActive = true

            let enableBytes = Self.enableSequence(for: capabilities)
            Self.writeAll(fd: outputFD, bytes: enableBytes)
        }
    }

    public func restore() {
        _ = restoreIfActive()
    }

    private func restoreIfActive() -> Bool {
        state.withLock { s in
            guard s.isActive else { return false }
            s.isActive = false
            let savedOrig = s.originalTermios
            let savedFlags = s.originalInputFlags
            s.originalTermios = nil
            s.originalInputFlags = nil

            Self.crashActive.store(false, ordering: .releasing)

            let restoreBytes = Self.restoreSequence(for: capabilities)
            Self.writeAll(fd: outputFD, bytes: restoreBytes)

            if var orig = savedOrig {
                _ = tcsetattr(inputFD, TCSAFLUSH, &orig)
            }
            if let origFlags = savedFlags {
                _ = fcntl(inputFD, F_SETFL, origFlags)
            }
            return true
        }
    }

    public func suspend() {
        guard restoreIfActive() else { return }

        let controllers = Self.signalControllers.withLock { Array($0.values) }
        for controller in controllers {
            controller.detachTSTP()
        }

        _ = Darwin.signal(SIGTSTP, SIG_DFL)
        _ = Darwin.raise(SIGTSTP)
    }

    public func resume() throws(TerminalSessionError) {
        _ = Darwin.signal(SIGTSTP, SIG_IGN)

        let controllers = Self.signalControllers.withLock { Array($0.values) }
        for controller in controllers {
            controller.attachTSTP()
        }

        try enter()
    }

    public func makeInputStream() -> AsyncStream<[UInt8]> {
        Self.makeInputStream(fd: inputFD)
    }

    public func makeSignalStream() -> AsyncStream<TerminalSignal> {
        Self.makeSignalStream(outputFD: outputFD)
    }

    public static func makeInputStream(fd: Int32 = STDIN_FILENO) -> AsyncStream<[UInt8]> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let initialFlags = fcntl(fd, F_GETFL)
            let addedNonBlock = initialFlags >= 0 && (initialFlags & O_NONBLOCK) == 0
            if addedNonBlock {
                _ = fcntl(fd, F_SETFL, initialFlags | O_NONBLOCK)
            }

            let streamGuard = InputStreamGuard(fd: fd, addedNonBlock: addedNonBlock)
            let queue = DispatchQueue(label: "vesper.terminal.stdin", qos: .userInteractive)
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            let group = SourceGroup([source])

            source.setEventHandler {
                var buf = [UInt8](repeating: 0, count: 4096)
                while true {
                    switch streamGuard.readChunk(into: &buf) {
                    case .bytes(let chunk):
                        continuation.yield(chunk)
                    case .drained, .stopped:
                        return
                    case .retry:
                        continue
                    case .eof:
                        continuation.finish()
                        source.cancel()
                        return
                    }
                }
            }

            continuation.onTermination = { @Sendable _ in
                streamGuard.terminateAndRestoreFlags()
                group.cancelAll()
            }

            source.resume()
        }
    }

    public static func makeSignalStream(outputFD: Int32 = STDOUT_FILENO) -> AsyncStream<TerminalSignal> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let queue = DispatchQueue(label: "vesper.terminal.signals", qos: .userInteractive)

            // Mandatory SIG_IGN before resuming DispatchSource for fatal/stop signals.
            _ = Darwin.signal(SIGINT, SIG_IGN)
            _ = Darwin.signal(SIGTERM, SIG_IGN)
            _ = Darwin.signal(SIGTSTP, SIG_IGN)

            let winch = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: queue)
            winch.setEventHandler {
                if let size = TerminalSize.current(fd: outputFD) {
                    continuation.yield(.resize(size))
                }
            }

            let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
            sigint.setEventHandler {
                continuation.yield(.interrupt)
            }

            let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
            sigterm.setEventHandler {
                continuation.yield(.terminate)
            }

            let sigcont = DispatchSource.makeSignalSource(signal: SIGCONT, queue: queue)
            sigcont.setEventHandler {
                continuation.yield(.resume)
            }

            let fixedSources: [any DispatchSourceProtocol] = [winch, sigint, sigterm, sigcont]
            let controller = SignalController(
                queue: queue,
                continuation: continuation,
                fixedSources: fixedSources
            )
            let controllerID = ObjectIdentifier(controller)
            Self.signalControllers.withLock { $0[controllerID] = controller }

            continuation.onTermination = { @Sendable _ in
                Self.signalControllers.withLock { _ = $0.removeValue(forKey: controllerID) }
                controller.terminate()
            }

            for source in fixedSources {
                source.resume()
            }
        }
    }

    public static func installCrashHandlers() {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = crashSignalHandler
        sigemptyset(&action.sa_mask)
        action.sa_flags = Int32(SA_RESETHAND)
        _ = sigaction(SIGABRT, &action, nil)
        _ = sigaction(SIGSEGV, &action, nil)
        _ = sigaction(SIGBUS, &action, nil)
        _ = sigaction(SIGILL, &action, nil)
    }

    // SAFETY: Uses only lock-free Atomic, StaticString pointers, Darwin.write, tcsetattr, and fcntl.
    public static func emergencyRestoreFromSignal() {
        guard crashActive.exchange(false, ordering: .acquiring) else { return }

        let outFD = crashOutputFD
        let inFD = crashInputFD
        let savedFlags = crashSavedInputFlags

        if outFD >= 0 {
            let seq = staticTeardownSequence(
                kittyGraphics: crashKittyGraphics,
                kittyKeyboard: crashKittyKeyboard
            )
            writeStaticAsyncSignalSafe(fd: outFD, sequence: seq)
        }

        if inFD >= 0 {
            var saved = crashSavedTermios
            _ = tcsetattr(inFD, TCSANOW, &saved)
            if savedFlags >= 0 {
                _ = fcntl(inFD, F_SETFL, savedFlags)
            }
        }
    }

    private static let crashSignalHandler: @convention(c) (Int32) -> Void = { sig in
        TerminalSession.emergencyRestoreFromSignal()
        _ = Darwin.signal(sig, SIG_DFL)
        _ = Darwin.raise(sig)
    }

    private static func staticTeardownSequence(
        kittyGraphics: Bool,
        kittyKeyboard: Bool
    ) -> StaticString {
        switch (kittyGraphics, kittyKeyboard) {
        case (true, true): return teardownAll
        case (false, true): return teardownKeyboardOnly
        case (true, false): return teardownGraphicsOnly
        case (false, false): return teardownStandard
        }
    }

    private static func writeStaticAsyncSignalSafe(fd: Int32, sequence: StaticString) {
        let ptr = sequence.utf8Start
        let total = sequence.utf8CodeUnitCount
        var written = 0
        while written < total {
            let n = Darwin.write(fd, ptr.advanced(by: written), total - written)
            if n > 0 {
                written += n
            } else if Darwin.errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    private static func writeAll(fd: Int32, bytes: [UInt8]) {
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else {
                    let err = Darwin.errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let ready = poll(&pfd, 1, -1)
                        if ready < 0 && Darwin.errno != EINTR {
                            break
                        }
                        if ready > 0 && (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                            break
                        }
                        continue
                    }
                    break
                }
            }
        }
    }
}
