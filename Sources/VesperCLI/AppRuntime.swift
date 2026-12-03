import Darwin
import Foundation
import Synchronization
import VesperCore
import VesperFS
import VesperPreview
import VesperTerminal
import VesperUI

public enum AppRuntimeError: Error, Sendable, Equatable, CustomStringConvertible {
    case notATerminal
    case terminalSetupFailed(TerminalSessionError)
    case cwdFileWriteFailed(path: String, reason: String)

    public var description: String {
        switch self {
        case .notATerminal:
            return "\(VesperMetadata.name) requires an interactive terminal (TTY) on stdin and stdout."
        case .terminalSetupFailed(let error):
            return "Failed to initialize terminal (\(error.operation), errno \(error.errno))."
        case .cwdFileWriteFailed(let path, let reason):
            return "Failed to write cwd file '\(path)': \(reason)"
        }
    }
}

public enum AppRuntime {
    private static let escapeTimeout: Duration = .milliseconds(35)

    // Coordinates raw stdin chunk decoding with the 35ms Escape disambiguation timer without races.
    private final class InputDecoderBox: Sendable {
        private struct State {
            var parser = InputParser()
            var generation: UInt64 = 0
            var readyEscapeGeneration: UInt64?
            var escapeTimerTask: Task<Void, Never>?
        }

        private let state = Mutex<State>(State())

        func feed(
            _ bytes: [UInt8],
            continuation: AsyncStream<RuntimeEvent>.Continuation
        ) -> [TerminalEvent] {
            let (events, pendingGen): ([TerminalEvent], UInt64?) = state.withLock { s in
                s.escapeTimerTask?.cancel()
                s.escapeTimerTask = nil
                s.readyEscapeGeneration = nil
                s.generation &+= 1
                let parsed = s.parser.feed(bytes)
                let gen: UInt64? = s.parser.hasPendingEscape ? s.generation : nil
                return (parsed, gen)
            }

            if let pendingGen {
                let timerTask = Task.detached(priority: .high) { [self] in
                    do {
                        try await Task.sleep(for: AppRuntime.escapeTimeout)
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    let shouldYield = self.state.withLock { s -> Bool in
                        guard s.generation == pendingGen, s.parser.hasPendingEscape else {
                            return false
                        }
                        s.readyEscapeGeneration = pendingGen
                        return true
                    }
                    if shouldYield {
                        continuation.yield(.escapeTimeout)
                    }
                }

                state.withLock { s in
                    if s.generation == pendingGen {
                        s.escapeTimerTask = timerTask
                    } else {
                        timerTask.cancel()
                    }
                }
            }

            return events
        }

        func flushPendingEscapeIfReady() -> [TerminalEvent] {
            state.withLock { s in
                guard let ready = s.readyEscapeGeneration,
                      ready == s.generation,
                      s.parser.hasPendingEscape else {
                    return []
                }
                s.readyEscapeGeneration = nil
                s.escapeTimerTask = nil
                return s.parser.flushPendingEscape()
            }
        }

        func cancelTimer() {
            state.withLock { s in
                s.escapeTimerTask?.cancel()
                s.escapeTimerTask = nil
                s.readyEscapeGeneration = nil
            }
        }
    }

    public static func run(config: CLIConfig) async throws(AppRuntimeError) {
        guard isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0 else {
            throw .notATerminal
        }

        TerminalSession.installCrashHandlers()

        let environment = ProcessInfo.processInfo.environment
        let homeDirectory = environment["HOME"]
        let detectedCapabilities = TerminalCapabilities.detect(environment: environment)
        let graphicsEnabled = detectedCapabilities.kittyGraphics && !config.disableGraphics
        let effectiveCapabilities = TerminalCapabilities(
            trueColor: detectedCapabilities.trueColor,
            synchronizedOutput: detectedCapabilities.synchronizedOutput,
            kittyKeyboard: detectedCapabilities.kittyKeyboard,
            kittyGraphics: graphicsEnabled,
            osc8Hyperlinks: detectedCapabilities.osc8Hyperlinks,
            osc52Clipboard: detectedCapabilities.osc52Clipboard
        )

        let theme = config.theme.theme
        let icons = config.icons.resolve(for: detectedCapabilities)

        let session = TerminalSession(
            inputFD: STDIN_FILENO,
            outputFD: STDOUT_FILENO,
            capabilities: effectiveCapabilities
        )
        do {
            try session.enter()
        } catch {
            throw .terminalSetupFailed(error)
        }
        defer {
            session.restore()
        }

        var terminalSize = TerminalSize.current(fd: session.outputFD)
            ?? TerminalSize(rows: 24, cols: 80)

        let (initialPath, initialSelectionMemory) = resolveInitialDirectory(config.startPath)
        var state = ExplorerState(
            currentPath: initialPath,
            selectionMemory: initialSelectionMemory,
            showHidden: config.showHidden,
            terminalCols: Int(terminalSize.cols),
            terminalRows: Int(terminalSize.rows)
        )

        var screenBuffer = ScreenBuffer(cols: state.terminalCols, rows: state.terminalRows)
        var translator = InputTranslator()
        var imageLayer = KittyImageLayerState()
        var currentPreviewModel: PreviewPaneModel = .empty
        var currentPreviewImage: ActiveImagePayload?
        var displayedPreviewPath: String?
        var lastRenderOutput: RenderOutput?

        let (eventStream, eventContinuation) = AsyncStream<RuntimeEvent>.makeStream(
            bufferingPolicy: .unbounded
        )
        let executor = EffectExecutor(
            continuation: eventContinuation,
            capabilities: detectedCapabilities,
            disableGraphics: config.disableGraphics
        )
        let decoder = InputDecoderBox()

        let stdinTask = Task.detached(priority: .high) {
            for await chunk in session.makeInputStream() {
                if Task.isCancelled { break }
                let events = decoder.feed(chunk, continuation: eventContinuation)
                for event in events {
                    eventContinuation.yield(.terminal(event))
                }
            }
            eventContinuation.yield(.action(.quit))
        }

        let signalTask = Task.detached(priority: .high) {
            for await signal in session.makeSignalStream() {
                if Task.isCancelled { break }
                eventContinuation.yield(.terminal(.signal(signal)))
            }
        }

        defer {
            decoder.cancelTimer()
            stdinTask.cancel()
            signalTask.cancel()
            eventContinuation.finish()
        }

        func currentPreviewRect() -> PaneRect? {
            if let placement = lastRenderOutput?.imagePlacement {
                return placement
            }
            return EffectExecutor.defaultPreviewImageRect(for: terminalSize)
        }

        func renderFrame() {
            guard session.isActive else { return }

            let context = RenderContext(
                state: state,
                preview: currentPreviewModel,
                theme: theme,
                icons: icons,
                homeDirectory: homeDirectory,
                pendingKeys: translator.pendingDisplay
            )
            let output = ExplorerView.render(into: &screenBuffer, context: context)
            lastRenderOutput = output

            // Clear any Kitty image before painting text cells when the image layer is being hidden or suppressed by a modal.
            if !graphicsEnabled || currentPreviewImage == nil || output.imagePlacement == nil {
                let clearBytes = imageLayer.clearSequence()
                if !clearBytes.isEmpty {
                    Self.writeAll(fd: session.outputFD, bytes: clearBytes)
                }
            }

            screenBuffer.flush(fd: session.outputFD, capabilities: effectiveCapabilities)

            let imageBytes = imageLayer.update(
                candidate: currentPreviewImage,
                placement: output.imagePlacement,
                terminalSize: terminalSize,
                graphicsEnabled: graphicsEnabled
            )
            if !imageBytes.isEmpty {
                Self.writeAll(fd: session.outputFD, bytes: imageBytes)
            }
        }

        func dispatch(_ action: ExplorerAction) async {
            let previousPath = state.currentPath
            let effects = ExplorerReducer.reduce(state: &state, action: action)

            for effect in effects {
                if case .loadPreview(let entry) = effect {
                    if let entry {
                        if displayedPreviewPath != entry.fullPath {
                            displayedPreviewPath = entry.fullPath
                            currentPreviewModel = .loading
                            currentPreviewImage = nil
                        }
                    } else {
                        displayedPreviewPath = nil
                        currentPreviewModel = .empty
                        currentPreviewImage = nil
                    }
                }
            }

            if state.currentPath != previousPath {
                await executor.watchDirectory(state.currentPath)
            }

            if !effects.isEmpty {
                await executor.execute(
                    effects,
                    terminalSize: terminalSize,
                    previewRect: currentPreviewRect()
                )
            }
        }

        func handleSuspend() {
            guard session.isActive else { return }
            decoder.cancelTimer()
            let clearBytes = imageLayer.clearSequence()
            if !clearBytes.isEmpty {
                Self.writeAll(fd: session.outputFD, bytes: clearBytes)
            }
            session.suspend()
        }

        func handleTerminalEvent(_ event: TerminalEvent) async {
            switch event {
            case .signal(let signal):
                switch signal {
                case .resize(let newSize):
                    terminalSize = newSize
                    screenBuffer.resize(cols: Int(newSize.cols), rows: Int(newSize.rows))
                    await dispatch(.terminalResized(cols: Int(newSize.cols), rows: Int(newSize.rows)))
                    if currentPreviewImage != nil, let selected = state.selectedEntry {
                        if session.isActive {
                            let clearBytes = imageLayer.clearSequence()
                            if !clearBytes.isEmpty {
                                Self.writeAll(fd: session.outputFD, bytes: clearBytes)
                            }
                        } else {
                            imageLayer.reset()
                        }
                        currentPreviewImage = nil
                        lastRenderOutput = nil
                        await executor.execute(
                            .loadPreview(selected),
                            terminalSize: terminalSize,
                            previewRect: EffectExecutor.defaultPreviewImageRect(for: terminalSize)
                        )
                    }

                case .interrupt, .terminate:
                    state.shouldQuit = true

                case .suspend:
                    handleSuspend()

                case .resume:
                    do {
                        try session.resume()
                    } catch {
                        state.shouldQuit = true
                        return
                    }
                    if let refreshedSize = TerminalSize.current(fd: session.outputFD) {
                        terminalSize = refreshedSize
                        screenBuffer.resize(cols: Int(refreshedSize.cols), rows: Int(refreshedSize.rows))
                        await dispatch(.terminalResized(cols: Int(refreshedSize.cols), rows: Int(refreshedSize.rows)))
                    } else {
                        screenBuffer.invalidate()
                    }
                    imageLayer.reset()
                    await executor.invalidatePreview(path: state.currentPath)
                    if let selected = state.selectedEntry {
                        await executor.invalidatePreview(path: selected.fullPath)
                    }
                    await dispatch(.refresh)
                }

            case .key(let key) where key.modifiers == .control && key.code == .character("c"):
                state.shouldQuit = true

            case .key(let key) where key.modifiers == .control && key.code == .character("z"):
                handleSuspend()

            default:
                let actions = translator.translate(
                    event,
                    mode: state.mode,
                    homeDirectory: homeDirectory
                )
                for action in actions {
                    await dispatch(action)
                    if state.shouldQuit { break }
                }
            }
        }

        await executor.watchDirectory(state.currentPath)
        await dispatch(.refresh)
        renderFrame()

        for await event in eventStream {
            switch event {
            case .terminal(let terminalEvent):
                await handleTerminalEvent(terminalEvent)

            case .escapeTimeout:
                let flushed = decoder.flushPendingEscapeIfReady()
                for terminalEvent in flushed {
                    await handleTerminalEvent(terminalEvent)
                    if state.shouldQuit { break }
                }

            case .action(let action):
                await dispatch(action)

            case .previewLoaded(let path, let modifiedSeconds, let size, let result):
                guard let selected = state.selectedEntry,
                      ExplorerState.normalizePath(path) == ExplorerState.normalizePath(selected.fullPath) else {
                    continue
                }
                let adapted = PreviewAdapter.adapt(result, entryKind: selected.kind)
                displayedPreviewPath = selected.fullPath
                currentPreviewModel = adapted.model
                if let image = adapted.image {
                    currentPreviewImage = ActiveImagePayload(
                        path: selected.fullPath,
                        modifiedSeconds: modifiedSeconds,
                        size: size,
                        image: image
                    )
                } else {
                    currentPreviewImage = nil
                }
                if case .directory(let entries, _) = result.content {
                    _ = ExplorerReducer.reduce(
                        state: &state,
                        action: .previewDirectoryLoaded(path: result.path, entries: entries)
                    )
                }

            case .directoryChanged(let path):
                guard ExplorerState.normalizePath(path) == state.currentPath else {
                    continue
                }
                await executor.invalidatePreview(path: path)
                if let selected = state.selectedEntry {
                    await executor.invalidatePreview(path: selected.fullPath)
                }
                await dispatch(.refresh)
            }

            if state.shouldQuit {
                break
            }

            if session.isActive {
                renderFrame()
            }
        }

        await executor.cancelAll()

        if session.isActive {
            let clearBytes = imageLayer.clearSequence()
            if !clearBytes.isEmpty {
                Self.writeAll(fd: session.outputFD, bytes: clearBytes)
            }
        }
        session.restore()

        if let cwdFile = config.cwdFile {
            try writeCwdFile(path: cwdFile, directory: state.currentPath)
        }
    }

    private static func resolveInitialDirectory(_ path: String) -> (String, [String: String]) {
        let normalized = ExplorerState.normalizePath(path)
        var st = stat()
        if stat(normalized, &st) == 0, (st.st_mode & S_IFMT) != S_IFDIR,
           let parent = ExplorerState.parentDirectory(of: normalized),
           let name = ExplorerState.lastPathComponent(of: normalized) {
            return (parent, [parent: name])
        }
        return (normalized, [:])
    }

    private static func writeCwdFile(path: String, directory: String) throws(AppRuntimeError) {
        let payload = Data("\(directory)\n".utf8)
        do {
            try payload.write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch {
            throw .cwdFileWriteFailed(path: path, reason: error.localizedDescription)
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
