import Darwin
import Dispatch
import Foundation
import Synchronization
import XCTest
import VesperTerminal

private final class SubprocessPTYDrainer: Sendable {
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
        let queue = DispatchQueue(label: "vesper.tests.cli-pty-drainer", qos: .userInteractive)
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

    func waitUntil(timeoutSeconds: Double = 2.0, predicate: ([UInt8]) -> Bool) -> [UInt8] {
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

    func clear() {
        state.withLock { $0.bytes.removeAll(keepingCapacity: true) }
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

final class AppRuntimeLifecycleTests: XCTestCase {
    private static let ghosttyEnable = TerminalSession.enableSequence(for: .ghostty)
    private static let altScreenEnter = Array("\u{1B}[?1049h".utf8)
    private static let altScreenExit = Array("\u{1B}[?1049l".utf8)
    private static let syncStart = Array("\u{1B}[?2026h".utf8)
    private static let syncEnd = Array("\u{1B}[?2026l".utf8)

    private func vesperExecutablePath() throws -> String {
        let bundleDir = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let path = bundleDir.appendingPathComponent("vesper").path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            throw XCTSkip("vesper executable not found at \(path)")
        }
        return path
    }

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
                    if err == EINTR { continue }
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

    private func spawnVesper(
        executable: String,
        arguments: [String],
        environment: [String],
        primaryFD: Int32,
        replicaFD: Int32
    ) throws -> pid_t {
        var fileActions: posix_spawn_file_actions_t?
        XCTAssertEqual(posix_spawn_file_actions_init(&fileActions), 0)
        defer { _ = posix_spawn_file_actions_destroy(&fileActions) }

        XCTAssertEqual(posix_spawn_file_actions_adddup2(&fileActions, replicaFD, STDIN_FILENO), 0)
        XCTAssertEqual(posix_spawn_file_actions_adddup2(&fileActions, replicaFD, STDOUT_FILENO), 0)
        XCTAssertEqual(posix_spawn_file_actions_adddup2(&fileActions, replicaFD, STDERR_FILENO), 0)
        XCTAssertEqual(posix_spawn_file_actions_addclose(&fileActions, primaryFD), 0)
        XCTAssertEqual(posix_spawn_file_actions_addclose(&fileActions, replicaFD), 0)

        var attr: posix_spawnattr_t?
        XCTAssertEqual(posix_spawnattr_init(&attr), 0)
        defer { _ = posix_spawnattr_destroy(&attr) }

        // Place child in its own non-orphaned process group (equivalent to setpgid(0, 0))
        // so SIGTSTP with SIG_DFL stops the child cleanly under waitpid(..., WUNTRACED).
        XCTAssertEqual(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP)), 0)
        XCTAssertEqual(posix_spawnattr_setpgroup(&attr, 0), 0)

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        defer {
            for ptr in argv {
                if let ptr { free(ptr) }
            }
        }

        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) }
        envp.append(nil)
        defer {
            for ptr in envp {
                if let ptr { free(ptr) }
            }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &fileActions, &attr, &argv, &envp)
        XCTAssertEqual(rc, 0, "posix_spawn failed with errno \(rc)")
        return pid
    }

    private func waitForStopOrExit(pid: pid_t, timeoutSeconds: Double = 2.0) -> Int32? {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            var status: Int32 = 0
            let res = waitpid(pid, &status, WUNTRACED | WNOHANG)
            if res == pid {
                return status
            }
            if res < 0 && Darwin.errno != EINTR {
                return nil
            }
            usleep(5_000)
        }
        return nil
    }

    private static func isStopped(_ status: Int32) -> Bool {
        (status & 0x7F) == 0x7F
    }

    private static func stopSignal(_ status: Int32) -> Int32 {
        (status >> 8) & 0xFF
    }

    private static func isExited(_ status: Int32) -> Bool {
        (status & 0x7F) == 0
    }

    private static func exitCode(_ status: Int32) -> Int32 {
        (status >> 8) & 0xFF
    }

    func testInteractiveNavigationAndSIGTSTPSIGCONTJobControlOverPTY() throws {
        let executable = try vesperExecutablePath()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vesper-pty-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(
            at: tempDir.appendingPathComponent("subdir", isDirectory: true),
            withIntermediateDirectories: true
        )
        for name in ["alpha.txt", "beta.txt", "gamma.txt"] {
            try Data("hello \(name)\n".utf8).write(to: tempDir.appendingPathComponent(name))
        }

        var primaryFD: Int32 = -1
        var replicaFD: Int32 = -1
        var ws = winsize(ws_row: 24, ws_col: 80, ws_xpixel: 800, ws_ypixel: 480)
        XCTAssertEqual(openpty(&primaryFD, &replicaFD, nil, nil, &ws), 0)

        let drainer = SubprocessPTYDrainer(fd: primaryFD)
        var childPID: pid_t = -1
        var childReaped = false
        defer {
            if childPID > 0 && !childReaped {
                _ = kill(childPID, SIGKILL)
                _ = kill(childPID, SIGCONT)
                var status: Int32 = 0
                _ = waitpid(childPID, &status, 0)
            }
            drainer.stop()
            close(primaryFD)
            close(replicaFD)
        }

        childPID = try spawnVesper(
            executable: executable,
            arguments: ["--no-graphics", tempDir.path],
            environment: [
                "TERM=xterm-ghostty",
                "TERM_PROGRAM=ghostty",
                "HOME=\(tempDir.path)",
                "PATH=/usr/bin:/bin",
            ],
            primaryFD: primaryFD,
            replicaFD: replicaFD
        )

        // Wait for initial alt-screen entry and first rendered frame.
        let initialBytes = drainer.waitUntil(timeoutSeconds: 3.0) { bytes in
            bytes.firstIndex(ofSubsequence: Self.altScreenEnter) != nil
                && bytes.firstIndex(ofSubsequence: Self.syncEnd) != nil
        }
        XCTAssertNotNil(initialBytes.firstIndex(ofSubsequence: Self.altScreenEnter))
        XCTAssertNotNil(initialBytes.firstIndex(ofSubsequence: Self.syncEnd))

        var activeTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &activeTermios), 0)
        XCTAssertEqual(activeTermios.c_cc.16, 1)
        XCTAssertEqual(activeTermios.c_cc.17, 0)
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        // Issue #1: Separate single-byte keypresses (j, k, l, h) must not trigger premature EXIT=0.
        for key in ["j", "k", "l", "h"] {
            writeAll(fd: primaryFD, bytes: Array(key.utf8))
            usleep(25_000)
        }

        var pollStatus: Int32 = 0
        XCTAssertEqual(waitpid(childPID, &pollStatus, WNOHANG | WUNTRACED), 0, "vesper exited prematurely after j/k/l/h keypresses")

        // Issue #2 & #3: Suspend via Ctrl+Z stops cleanly, restores cooked mode, and clears O_NONBLOCK.
        drainer.clear()
        writeAll(fd: primaryFD, bytes: [0x1A])

        let stopStatus1 = try XCTUnwrap(waitForStopOrExit(pid: childPID, timeoutSeconds: 2.0))
        XCTAssertTrue(Self.isStopped(stopStatus1), "expected WIFSTOPPED after Ctrl+Z, got status \(stopStatus1)")
        XCTAssertEqual(Self.stopSignal(stopStatus1), SIGTSTP)

        let suspendBytes = drainer.waitUntil(timeoutSeconds: 1.0) { bytes in
            bytes.firstIndex(ofSubsequence: Self.altScreenExit) != nil
        }
        XCTAssertNotNil(suspendBytes.firstIndex(ofSubsequence: Self.altScreenExit))
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        var suspendedTermios = termios()
        XCTAssertEqual(tcgetattr(replicaFD, &suspendedTermios), 0)
        XCTAssertNotEqual(suspendedTermios.c_lflag & tcflag_t(ICANON), 0)

        // Issue #2 & #3: SIGCONT resumes once without re-suspending and without primary-screen render leak.
        drainer.clear()
        XCTAssertEqual(kill(childPID, SIGCONT), 0)

        let resumeBytes = drainer.waitUntil(timeoutSeconds: 2.0) { bytes in
            bytes.firstIndex(ofSubsequence: Self.ghosttyEnable) != nil
                && bytes.firstIndex(ofSubsequence: Self.syncEnd) != nil
        }
        let enableIdx = try XCTUnwrap(resumeBytes.firstIndex(ofSubsequence: Self.ghosttyEnable))
        let frameStartIdx = try XCTUnwrap(resumeBytes.firstIndex(ofSubsequence: Self.syncStart))
        XCTAssertEqual(enableIdx, 0, "unexpected bytes emitted onto primary screen before session.resume()")
        XCTAssertLessThan(
            enableIdx,
            frameStartIdx,
            "frame bytes were emitted onto primary screen before alt-screen and Kitty keyboard re-entry"
        )

        usleep(60_000)
        XCTAssertEqual(
            waitpid(childPID, &pollStatus, WNOHANG | WUNTRACED),
            0,
            "vesper re-suspended or exited unexpectedly after SIGCONT"
        )
        XCTAssertNotEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)

        // Second suspend via external SIGTSTP verifies SIGTSTP dispatch source was re-attached on resume.
        drainer.clear()
        XCTAssertEqual(kill(childPID, SIGTSTP), 0)

        let stopStatus2 = try XCTUnwrap(waitForStopOrExit(pid: childPID, timeoutSeconds: 2.0))
        XCTAssertTrue(Self.isStopped(stopStatus2), "expected WIFSTOPPED after external SIGTSTP, got status \(stopStatus2)")
        XCTAssertEqual(Self.stopSignal(stopStatus2), SIGTSTP)

        drainer.clear()
        XCTAssertEqual(kill(childPID, SIGCONT), 0)

        let resumeBytes2 = drainer.waitUntil(timeoutSeconds: 2.0) { bytes in
            bytes.firstIndex(ofSubsequence: Self.altScreenEnter) != nil
                && bytes.firstIndex(ofSubsequence: Self.syncEnd) != nil
        }
        let altEnterIdx2 = try XCTUnwrap(resumeBytes2.firstIndex(ofSubsequence: Self.altScreenEnter))
        let frameStartIdx2 = try XCTUnwrap(resumeBytes2.firstIndex(ofSubsequence: Self.syncStart))
        XCTAssertLessThan(altEnterIdx2, frameStartIdx2)

        usleep(50_000)
        XCTAssertEqual(waitpid(childPID, &pollStatus, WNOHANG | WUNTRACED), 0)

        // Interactive input still works post-resume, and 'q' exits cleanly with EXIT=0 and O_NONBLOCK cleared.
        writeAll(fd: primaryFD, bytes: Array("j".utf8))
        usleep(25_000)
        writeAll(fd: primaryFD, bytes: Array("q".utf8))

        let exitStatus = try XCTUnwrap(waitForStopOrExit(pid: childPID, timeoutSeconds: 2.0))
        childReaped = true
        XCTAssertTrue(Self.isExited(exitStatus), "expected clean exit after 'q', got status \(exitStatus)")
        XCTAssertEqual(Self.exitCode(exitStatus), 0)
        XCTAssertEqual(fcntl(replicaFD, F_GETFL) & O_NONBLOCK, 0)
    }
}

private extension Array where Element == UInt8 {
    func firstIndex(ofSubsequence needle: [UInt8]) -> Int? {
        guard !needle.isEmpty, count >= needle.count else { return nil }
        let limit = count - needle.count
        for i in 0...limit {
            var matched = true
            for j in 0..<needle.count {
                if self[i + j] != needle[j] {
                    matched = false
                    break
                }
            }
            if matched {
                return i
            }
        }
        return nil
    }
}
