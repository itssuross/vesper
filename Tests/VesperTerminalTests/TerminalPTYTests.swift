import Darwin
import Dispatch
import Synchronization
import XCTest
import VesperTerminal

private final class PTYDrainer: Sendable {
    private struct BufferState {
        var bytes: [UInt8] = []
        var closed: Bool = false
    }

    private let primaryFD: Int32
    private let wakeReadFD: Int32
    private let wakeWriteFD: Int32
    private let state = Mutex<BufferState>(BufferState())
    private let group = DispatchGroup()
    private let signal = DispatchSemaphore(value: 0)
    private let stopped = Atomic<Bool>(false)

    init(fd: Int32) {
        self.primaryFD = fd
        var pipeFDs: [Int32] = [-1, -1]
        precondition(pipe(&pipeFDs) == 0)
        self.wakeReadFD = pipeFDs[0]
        self.wakeWriteFD = pipeFDs[1]

        for targetFD in [fd, wakeReadFD, wakeWriteFD] {
            let flags = fcntl(targetFD, F_GETFL)
            if flags >= 0 {
                _ = fcntl(targetFD, F_SETFL, flags | O_NONBLOCK)
            }
        }

        group.enter()
        let queue = DispatchQueue(label: "vesper.tests.pty-drainer", qos: .userInteractive)
        queue.async { [self] in
            defer { self.group.leave() }
            self.drainLoop()
        }
    }

    deinit {
        stop()
    }

    private func drainLoop() {
        var buf = [UInt8](repeating: 0, count: 4096)
        var pfds = [
            pollfd(fd: primaryFD, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
        ]

        while true {
            pfds[0].revents = 0
            pfds[1].revents = 0
            let ready = poll(&pfds, 2, -1)
            if ready < 0 {
                if Darwin.errno == EINTR { continue }
                break
            }

            if (pfds[0].revents & Int16(POLLIN)) != 0 {
                var readAny = false
                while true {
                    let n = Darwin.read(primaryFD, &buf, buf.count)
                    if n > 0 {
                        let chunk = Array(buf[0..<n])
                        state.withLock { $0.bytes.append(contentsOf: chunk) }
                        readAny = true
                    } else if n == 0 {
                        state.withLock { $0.closed = true }
                        signal.signal()
                        return
                    } else {
                        let err = Darwin.errno
                        if err == EAGAIN || err == EWOULDBLOCK { break }
                        if err == EINTR { continue }
                        state.withLock { $0.closed = true }
                        signal.signal()
                        return
                    }
                }
                if readAny {
                    signal.signal()
                }
            }

            if (pfds[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                while true {
                    let n = Darwin.read(primaryFD, &buf, buf.count)
                    if n > 0 {
                        let chunk = Array(buf[0..<n])
                        state.withLock { $0.bytes.append(contentsOf: chunk) }
                    } else {
                        break
                    }
                }
                state.withLock { $0.closed = true }
                signal.signal()
                return
            }

            if (pfds[1].revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL)) != 0 {
                return
            }
        }
    }

    func takeWhen(timeoutSeconds: Double = 1.0, predicate: ([UInt8]) -> Bool) -> [UInt8] {
        let deadline = DispatchTime.now() + timeoutSeconds
        while true {
            let result: [UInt8]? = state.withLock { s in
                if predicate(s.bytes) || s.closed {
                    let out = s.bytes
                    s.bytes.removeAll(keepingCapacity: true)
                    return out
                }
                return nil
            }
            if let result {
                return result
            }
            if signal.wait(timeout: deadline) == .timedOut {
                return state.withLock { s in
                    let out = s.bytes
                    s.bytes.removeAll(keepingCapacity: true)
                    return out
                }
            }
        }
    }

    func takeAvailable() -> [UInt8] {
        state.withLock { s in
            let out = s.bytes
            s.bytes.removeAll(keepingCapacity: true)
            return out
        }
    }

    func stop() {
        guard !stopped.exchange(true, ordering: .acquiringAndReleasing) else { return }
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriteFD, &byte, 1)
        group.wait()
        close(wakeReadFD)
        close(wakeWriteFD)
    }
}

final class TerminalPTYTests: XCTestCase {
    private static let syncEndBytes = Array("\u{1B}[?2026l".utf8)

    private func writeAll(fd: Int32, bytes: [UInt8]) {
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
                        _ = poll(&pfd, 1, 1000)
                        continue
                    }
                    break
                }
            }
        }
    }

    func testTerminalSizeQueryOverOpenPTYAndNonTTYFallback() throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 40, ws_col: 120, ws_xpixel: 1200, ws_ypixel: 800)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        defer {
            close(primaryFD)
            close(replicaFD)
        }

        let size = try XCTUnwrap(TerminalSize.current(fd: replicaFD))
        XCTAssertEqual(size.rows, 40)
        XCTAssertEqual(size.cols, 120)
        XCTAssertEqual(size.xPixel, 1200)
        XCTAssertEqual(size.yPixel, 800)
        XCTAssertEqual(size.cellWidthPx, 10.0, accuracy: 0.001)
        XCTAssertEqual(size.cellHeightPx, 20.0, accuracy: 0.001)

        var pipeFDs: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&pipeFDs), 0)
        defer {
            close(pipeFDs[0])
            close(pipeFDs[1])
        }
        XCTAssertNil(TerminalSize.current(fd: pipeFDs[0]))
    }

    func testTerminalSessionEnterRestoreTermiosAndSequences() throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        var initialTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &initialTermios), 0)
        XCTAssertNotEqual(initialTermios.c_lflag & tcflag_t(ICANON), 0)
        XCTAssertNotEqual(initialTermios.c_lflag & tcflag_t(ECHO), 0)

        let session = TerminalSession(
            inputFD: replicaFD,
            outputFD: replicaFD,
            capabilities: .ghostty
        )
        defer { session.restore() }

        try session.enter()
        XCTAssertTrue(session.isActive)

        var rawTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &rawTermios), 0)
        XCTAssertEqual(rawTermios.c_lflag & tcflag_t(ICANON), 0)
        XCTAssertEqual(rawTermios.c_lflag & tcflag_t(ECHO), 0)
        XCTAssertEqual(rawTermios.c_lflag & tcflag_t(ISIG), 0)
        XCTAssertEqual(rawTermios.c_cc.16, 1)
        XCTAssertEqual(rawTermios.c_cc.17, 0)
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        let expectedEnter = "\u{1B}[?1049h\u{1B}[?25l\u{1B}[?2004h\u{1B}[?1000;1006h\u{1B}[>1u"
        let enterBytes = drainer.takeWhen { $0.count >= expectedEnter.utf8.count }
        XCTAssertEqual(String(decoding: enterBytes, as: UTF8.self), expectedEnter)

        session.restore()
        XCTAssertFalse(session.isActive)

        var restoredTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &restoredTermios), 0)
        XCTAssertEqual(restoredTermios.c_lflag, initialTermios.c_lflag)
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        let expectedRestore =
            "\u{1B}_Ga=d,d=A,q=2\u{1B}\\\u{1B}[<u\u{1B}[?1000;1006l\u{1B}[?2004l\u{1B}[?25h\u{1B}[?1049l"
        let restoreBytes = drainer.takeWhen { $0.count >= expectedRestore.utf8.count }
        XCTAssertEqual(String(decoding: restoreBytes, as: UTF8.self), expectedRestore)

        session.restore()
        XCTAssertTrue(drainer.takeWhen(timeoutSeconds: 0.02) { !$0.isEmpty }.isEmpty)
    }

    func testScreenBufferFlushOverPTY() throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 8, ws_col: 20, ws_xpixel: 200, ws_ypixel: 160)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)
        defer { session.restore() }

        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }

        var screen = ScreenBuffer(cols: 20, rows: 8)
        screen.writeString(x: 0, y: 0, maxWidth: 20, text: "Vesper PTY")
        screen.flush(fd: replicaFD, capabilities: .ghostty)

        let frame1Bytes = drainer.takeWhen { $0.ends(with: Self.syncEndBytes) }
        let frame1 = String(decoding: frame1Bytes, as: UTF8.self)
        XCTAssertTrue(frame1.hasPrefix("\u{1B}[?2026h"))
        XCTAssertTrue(frame1.contains("Vesper PTY"))
        XCTAssertTrue(frame1.hasSuffix("\u{1B}[?2026l"))

        screen.flush(fd: replicaFD, capabilities: .ghostty)
        XCTAssertTrue(drainer.takeWhen(timeoutSeconds: 0.02) { !$0.isEmpty }.isEmpty)
    }

    func testScreenBufferLargeFlushOnNonBlockingPTY() throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 8, ws_col: 20, ws_xpixel: 200, ws_ypixel: 160)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)
        defer { session.restore() }

        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }

        let flags = fcntl(replicaFD, F_GETFL)
        XCTAssertGreaterThanOrEqual(flags, 0)
        XCTAssertEqual(fcntl(replicaFD, F_SETFL, flags | O_NONBLOCK), 0)

        // Unique RGB foreground/background per cell produces > 5 KB (> macOS PTY buffer).
        var screen = ScreenBuffer(cols: 20, rows: 8)
        for y in 0..<8 {
            for x in 0..<20 {
                let r = UInt8((x * 12) & 0xFF)
                let g = UInt8((y * 30) & 0xFF)
                let b = UInt8(((x + y) * 9) & 0xFF)
                screen.setCell(
                    x: x,
                    y: y,
                    Cell.make("X", fg: .rgb(r, g, b), bg: .rgb(b, r, g))
                )
            }
        }
        screen.flush(fd: replicaFD, capabilities: .ghostty)

        let frameBytes = drainer.takeWhen(timeoutSeconds: 1.0) { $0.ends(with: Self.syncEndBytes) }
        let frame = String(decoding: frameBytes, as: UTF8.self)
        XCTAssertGreaterThan(frameBytes.count, 4096)
        XCTAssertTrue(frame.hasPrefix("\u{1B}[?2026h"))
        XCTAssertTrue(frame.hasSuffix("\u{1B}[?2026l"))
    }

    func testMakeInputStreamReceivesBytesFromPTYPrimary() async throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)
        defer { session.restore() }

        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }

        let stream = session.makeInputStream()
        let payload = Array("j\u{1B}[97;5u".utf8)

        let readerTask = Task<[UInt8], Never> {
            var received: [UInt8] = []
            for await chunk in stream {
                received.append(contentsOf: chunk)
                if received.count >= payload.count {
                    break
                }
            }
            return received
        }

        writeAll(fd: primaryFD, bytes: payload)

        let received = await readerTask.value
        var parser = InputParser()
        let events = parser.feed(received)
        XCTAssertEqual(events, [
            .key(TerminalKey(code: .character("j"))),
            .key(TerminalKey(code: .character("a"), modifiers: .control)),
        ])
    }

    func testMakeInputStreamSurvivesMultiChunkKeypressesAndEndsOnTrueEOF() async throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        var primaryClosed = false
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            if !primaryClosed {
                close(primaryFD)
            }
            close(replicaFD)
        }

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)
        defer { session.restore() }

        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }

        let stream = session.makeInputStream()
        var iterator = stream.makeAsyncIterator()

        writeAll(fd: primaryFD, bytes: Array("j".utf8))
        let firstChunk = await iterator.next()
        XCTAssertEqual(firstChunk, Array("j".utf8))

        try await Task.sleep(for: .milliseconds(25))

        writeAll(fd: primaryFD, bytes: Array("k".utf8))
        let secondChunk = await iterator.next()
        XCTAssertEqual(secondChunk, Array("k".utf8))

        drainer.stop()
        close(primaryFD)
        primaryClosed = true

        let eofChunk = await iterator.next()
        XCTAssertNil(eofChunk)
    }

    func testONonBlockRestoredAfterSessionRestoreAndStandaloneInputStreamCancellation() async throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        // Case 1: Blocking fd -> enter sets O_NONBLOCK -> restore clears O_NONBLOCK.
        let initialFlags = fcntl(replicaFD, F_GETFL)
        XCTAssertGreaterThanOrEqual(initialFlags, 0)
        XCTAssertEqual(initialFlags & O_NONBLOCK, 0)

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)
        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        session.restore()
        let restoreLen = TerminalSession.restoreSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= restoreLen }
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        // Case 2: Standalone makeInputStream sets O_NONBLOCK and clears it on cancellation.
        let standaloneStream = TerminalSession.makeInputStream(fd: replicaFD)
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)
        let readerTask = Task<Void, Never> {
            for await _ in standaloneStream {
                break
            }
        }
        readerTask.cancel()
        await readerTask.value
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        // Case 3: Pre-existing O_NONBLOCK is preserved across enter() and restore().
        XCTAssertEqual(fcntl(replicaFD, F_SETFL, initialFlags | O_NONBLOCK), 0)
        try session.enter()
        _ = drainer.takeWhen { $0.count >= enableLen }
        session.restore()
        _ = drainer.takeWhen { $0.count >= restoreLen }
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)
        XCTAssertEqual(fcntl(replicaFD, F_SETFL, initialFlags), 0)
    }

    func testONonBlockReappliedAfterExternalClearAndResume() async throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)
        defer { session.restore() }

        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        let restoreLen = TerminalSession.restoreSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }

        let stream = session.makeInputStream()
        var iterator = stream.makeAsyncIterator()

        session.restore()
        _ = drainer.takeWhen { $0.count >= restoreLen }

        // Simulate shell clearing O_NONBLOCK while suspended.
        let flagsAfterRestore = fcntl(replicaFD, F_GETFL)
        XCTAssertGreaterThanOrEqual(flagsAfterRestore, 0)
        XCTAssertEqual(fcntl(replicaFD, F_SETFL, flagsAfterRestore & ~O_NONBLOCK), 0)
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        try session.resume()
        _ = drainer.takeWhen { $0.count >= enableLen }
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        writeAll(fd: primaryFD, bytes: Array("a".utf8))
        let first = await iterator.next()
        XCTAssertEqual(first, Array("a".utf8))

        try await Task.sleep(for: .milliseconds(25))

        writeAll(fd: primaryFD, bytes: Array("b".utf8))
        let second = await iterator.next()
        XCTAssertEqual(second, Array("b".utf8))
    }

    func testInactiveSuspendIsNoOpAndEmergencyRestoreRestoresFlags() throws {
        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)

        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)
        let drainer = PTYDrainer(fd: primaryFD)
        defer {
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        let session = TerminalSession(inputFD: replicaFD, outputFD: replicaFD, capabilities: .ghostty)

        // Calling suspend() while inactive must be a no-op and must not raise SIGTSTP.
        session.suspend()
        XCTAssertFalse(session.isActive)

        var initialTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &initialTermios), 0)
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        try session.enter()
        let enableLen = TerminalSession.enableSequence(for: .ghostty).count
        _ = drainer.takeWhen { $0.count >= enableLen }
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        TerminalSession.emergencyRestoreFromSignal()
        let restoreLen = TerminalSession.restoreSequence(for: .ghostty).count
        let restoreBytes = drainer.takeWhen { $0.count >= restoreLen }
        XCTAssertEqual(restoreBytes, TerminalSession.restoreSequence(for: .ghostty))
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        var restoredTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &restoredTermios), 0)
        // Darwin sets transient PENDIN when re-enabling ICANON via TCSANOW.
        XCTAssertEqual(restoredTermios.c_lflag & ~tcflag_t(PENDIN), initialTermios.c_lflag)

        session.restore()
    }
}

private extension Array where Element == UInt8 {
    func ends(with suffix: [UInt8]) -> Bool {
        guard count >= suffix.count else { return false }
        let start = count - suffix.count
        for i in 0..<suffix.count {
            if self[start + i] != suffix[i] {
                return false
            }
        }
        return true
    }
}
