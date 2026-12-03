public struct InputParser: Sendable {
    private enum State: Sendable, Equatable {
        case ground
        case utf8(expectedLength: Int)
        case escape
        case csi
        case ss3
        case apc
        case apcEsc
        case osc
        case oscEsc
        case bracketedPaste
    }

    public static let maxPasteBytes = 65_536

    private static let pasteEndSentinel: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]
    private static let maxCSILength = 128

    private var state: State = .ground
    private var utf8Buf: [UInt8] = []
    private var csiBuf: [UInt8] = []
    private var pasteBuf: [UInt8] = []
    private var pasteSentinelMatched = 0

    public init() {
        utf8Buf.reserveCapacity(4)
        csiBuf.reserveCapacity(32)
    }

    public var hasPendingEscape: Bool {
        state == .escape
    }

    public mutating func feed(_ bytes: [UInt8]) -> [TerminalEvent] {
        var events: [TerminalEvent] = []
        for byte in bytes {
            processByte(byte, into: &events)
        }
        return events
    }

    public mutating func flushPendingEscape() -> [TerminalEvent] {
        guard state == .escape else { return [] }
        state = .ground
        return [.key(TerminalKey(code: .escape))]
    }

    private mutating func processByte(_ byte: UInt8, into events: inout [TerminalEvent]) {
        switch state {
        case .ground:
            processGround(byte, into: &events)

        case .utf8(let expectedLength):
            if (byte & 0xC0) == 0x80 {
                utf8Buf.append(byte)
                if utf8Buf.count == expectedLength {
                    let decoded = String(decoding: utf8Buf, as: UTF8.self)
                    utf8Buf.removeAll(keepingCapacity: true)
                    state = .ground
                    if let ch = decoded.first {
                        events.append(.key(TerminalKey(code: .character(ch))))
                    }
                }
            } else {
                utf8Buf.removeAll(keepingCapacity: true)
                state = .ground
                processGround(byte, into: &events)
            }

        case .escape:
            processEscape(byte, into: &events)

        case .csi:
            if byte >= 0x40 && byte <= 0x7E {
                state = .ground
                if let event = parseCSI(params: csiBuf, final: byte) {
                    events.append(event)
                }
                csiBuf.removeAll(keepingCapacity: true)
            } else if byte >= 0x20 && byte <= 0x3F && csiBuf.count < Self.maxCSILength {
                csiBuf.append(byte)
            } else {
                csiBuf.removeAll(keepingCapacity: true)
                state = .ground
                if byte == 0x1B {
                    state = .escape
                }
            }

        case .ss3:
            state = .ground
            if let key = parseSS3(byte) {
                events.append(.key(key))
            }

        case .apc:
            if byte == 0x1B {
                state = .apcEsc
            }

        case .apcEsc:
            if byte == 0x5C {
                state = .ground
            } else if byte != 0x1B {
                state = .apc
            }

        case .osc:
            if byte == 0x07 {
                state = .ground
            } else if byte == 0x1B {
                state = .oscEsc
            }

        case .oscEsc:
            if byte == 0x5C {
                state = .ground
            } else if byte != 0x1B {
                state = .osc
            }

        case .bracketedPaste:
            processBracketedPaste(byte, into: &events)
        }
    }

    private mutating func processBracketedPaste(_ byte: UInt8, into events: inout [TerminalEvent]) {
        // pasteEndSentinel ("\e[201~") has 6 pairwise distinct bytes, so mismatch resets to 0 or 1 (on ESC).
        let sentinel = Self.pasteEndSentinel
        if byte == sentinel[pasteSentinelMatched] {
            pasteSentinelMatched += 1
            if pasteSentinelMatched == sentinel.count {
                let text = String(decoding: pasteBuf, as: UTF8.self)
                pasteBuf.removeAll(keepingCapacity: false)
                pasteSentinelMatched = 0
                state = .ground
                events.append(.paste(text))
            }
            return
        }

        if pasteSentinelMatched > 0 {
            let remaining = Self.maxPasteBytes - pasteBuf.count
            if remaining > 0 {
                let count = min(remaining, pasteSentinelMatched)
                pasteBuf.append(contentsOf: sentinel[0..<count])
            }
            pasteSentinelMatched = 0
        }

        if byte == sentinel[0] {
            pasteSentinelMatched = 1
        } else if pasteBuf.count < Self.maxPasteBytes {
            pasteBuf.append(byte)
        }
    }

    private mutating func processGround(_ byte: UInt8, into events: inout [TerminalEvent]) {
        switch byte {
        case 0x1B:
            state = .escape
        case 0x09:
            events.append(.key(TerminalKey(code: .tab)))
        case 0x0D:
            events.append(.key(TerminalKey(code: .enter)))
        case 0x7F, 0x08:
            events.append(.key(TerminalKey(code: .backspace)))
        case 0x01...0x07, 0x0A...0x0C, 0x0E...0x1A:
            let scalar = Unicode.Scalar(byte + 0x60)
            events.append(.key(TerminalKey(code: .character(Character(scalar)), modifiers: .control)))
        case 0x20...0x7E:
            let scalar = Unicode.Scalar(byte)
            events.append(.key(TerminalKey(code: .character(Character(scalar)))))
        case 0xC2...0xDF:
            utf8Buf.removeAll(keepingCapacity: true)
            utf8Buf.append(byte)
            state = .utf8(expectedLength: 2)
        case 0xE0...0xEF:
            utf8Buf.removeAll(keepingCapacity: true)
            utf8Buf.append(byte)
            state = .utf8(expectedLength: 3)
        case 0xF0...0xF4:
            utf8Buf.removeAll(keepingCapacity: true)
            utf8Buf.append(byte)
            state = .utf8(expectedLength: 4)
        default:
            break
        }
    }

    private mutating func processEscape(_ byte: UInt8, into events: inout [TerminalEvent]) {
        switch byte {
        case 0x5B:
            csiBuf.removeAll(keepingCapacity: true)
            state = .csi
        case 0x4F:
            state = .ss3
        case 0x5F:
            state = .apc
        case 0x5D:
            state = .osc
        case 0x1B:
            events.append(.key(TerminalKey(code: .escape)))
            state = .escape
        case 0x0D:
            state = .ground
            events.append(.key(TerminalKey(code: .enter, modifiers: .alt)))
        case 0x09:
            state = .ground
            events.append(.key(TerminalKey(code: .tab, modifiers: .alt)))
        case 0x7F, 0x08:
            state = .ground
            events.append(.key(TerminalKey(code: .backspace, modifiers: .alt)))
        case 0x01...0x07, 0x0A...0x0C, 0x0E...0x1A:
            state = .ground
            let scalar = Unicode.Scalar(byte + 0x60)
            events.append(.key(TerminalKey(code: .character(Character(scalar)), modifiers: [.control, .alt])))
        case 0x20...0x7E:
            state = .ground
            let scalar = Unicode.Scalar(byte)
            events.append(.key(TerminalKey(code: .character(Character(scalar)), modifiers: .alt)))
        default:
            state = .ground
            events.append(.key(TerminalKey(code: .escape)))
            processGround(byte, into: &events)
        }
    }

    private func parseSS3(_ byte: UInt8) -> TerminalKey? {
        switch byte {
        case 0x41: return TerminalKey(code: .up)
        case 0x42: return TerminalKey(code: .down)
        case 0x43: return TerminalKey(code: .right)
        case 0x44: return TerminalKey(code: .left)
        case 0x48: return TerminalKey(code: .home)
        case 0x46: return TerminalKey(code: .end)
        case 0x50: return TerminalKey(code: .function(1))
        case 0x51: return TerminalKey(code: .function(2))
        case 0x52: return TerminalKey(code: .function(3))
        case 0x53: return TerminalKey(code: .function(4))
        default: return nil
        }
    }

    private mutating func parseCSI(params: [UInt8], final: UInt8) -> TerminalEvent? {
        if params.first == 0x3C && (final == 0x4D || final == 0x6D) {
            return parseSGRMouse(params: Array(params.dropFirst()), isRelease: final == 0x6D)
        }

        if final == 0x75 {
            return parseKittyCSIu(params: params)
        }

        guard let (p1, p2) = parseTwoParams(params) else { return nil }
        let mods = decodeModifiers(p2)

        switch final {
        case 0x41: return .key(TerminalKey(code: .up, modifiers: mods))
        case 0x42: return .key(TerminalKey(code: .down, modifiers: mods))
        case 0x43: return .key(TerminalKey(code: .right, modifiers: mods))
        case 0x44: return .key(TerminalKey(code: .left, modifiers: mods))
        case 0x48: return .key(TerminalKey(code: .home, modifiers: mods))
        case 0x46: return .key(TerminalKey(code: .end, modifiers: mods))
        case 0x5A: return .key(TerminalKey(code: .backtab, modifiers: mods))
        case 0x50: return .key(TerminalKey(code: .function(1), modifiers: mods))
        case 0x51: return .key(TerminalKey(code: .function(2), modifiers: mods))
        case 0x52:
            if params.isEmpty || p1 == 1 {
                return .key(TerminalKey(code: .function(3), modifiers: mods))
            }
            return nil
        case 0x53: return .key(TerminalKey(code: .function(4), modifiers: mods))
        case 0x7E:
            switch p1 {
            case 200:
                pasteBuf.removeAll(keepingCapacity: false)
                pasteSentinelMatched = 0
                state = .bracketedPaste
                return nil
            case 1, 7: return .key(TerminalKey(code: .home, modifiers: mods))
            case 3: return .key(TerminalKey(code: .delete, modifiers: mods))
            case 4, 8: return .key(TerminalKey(code: .end, modifiers: mods))
            case 5: return .key(TerminalKey(code: .pageUp, modifiers: mods))
            case 6: return .key(TerminalKey(code: .pageDown, modifiers: mods))
            case 11: return .key(TerminalKey(code: .function(1), modifiers: mods))
            case 12: return .key(TerminalKey(code: .function(2), modifiers: mods))
            case 13: return .key(TerminalKey(code: .function(3), modifiers: mods))
            case 14: return .key(TerminalKey(code: .function(4), modifiers: mods))
            case 15: return .key(TerminalKey(code: .function(5), modifiers: mods))
            case 17: return .key(TerminalKey(code: .function(6), modifiers: mods))
            case 18: return .key(TerminalKey(code: .function(7), modifiers: mods))
            case 19: return .key(TerminalKey(code: .function(8), modifiers: mods))
            case 20: return .key(TerminalKey(code: .function(9), modifiers: mods))
            case 21: return .key(TerminalKey(code: .function(10), modifiers: mods))
            case 23: return .key(TerminalKey(code: .function(11), modifiers: mods))
            case 24: return .key(TerminalKey(code: .function(12), modifiers: mods))
            default: return nil
            }
        default:
            return nil
        }
    }

    private func parseKittyCSIu(params: [UInt8]) -> TerminalEvent? {
        guard !params.isEmpty else { return nil }

        // Kitty format: <codepoint>[:<shifted>[:<base>]];<modifiers>[:<event-type>]
        var fields: [[UInt8]] = [[]]
        for b in params {
            if b == 0x3B {
                fields.append([])
            } else {
                fields[fields.count - 1].append(b)
            }
        }

        let codepointSub = splitSubparams(fields[0])
        guard let codepoint = parseDecimal(codepointSub[0]) else { return nil }

        var shiftedCodepoint: Int?
        if codepointSub.count >= 2 && !codepointSub[1].isEmpty {
            guard let parsed = parseDecimal(codepointSub[1]) else { return nil }
            shiftedCodepoint = parsed
        }
        if codepointSub.count >= 3 && !codepointSub[2].isEmpty {
            guard parseDecimal(codepointSub[2]) != nil else { return nil }
        }

        var modParam: Int?
        if fields.count >= 2 && !fields[1].isEmpty {
            let modSub = splitSubparams(fields[1])
            if !modSub[0].isEmpty {
                guard let parsedMod = parseDecimal(modSub[0]) else { return nil }
                modParam = parsedMod
            }
            if modSub.count >= 2 && !modSub[1].isEmpty {
                guard let eventType = parseDecimal(modSub[1]) else { return nil }
                if eventType == 3 {
                    return nil
                }
            }
        }

        var mods = decodeModifiers(modParam)
        let effectiveCodepoint: Int
        if mods.contains(.shift), let shifted = shiftedCodepoint {
            effectiveCodepoint = shifted
        } else {
            effectiveCodepoint = codepoint
        }

        let code: TerminalKeyCode
        switch effectiveCodepoint {
        case 27:
            code = .escape
        case 13, 57414:
            code = .enter
        case 9:
            if mods.contains(.shift) {
                mods.remove(.shift)
                code = .backtab
            } else {
                code = .tab
            }
        case 127, 8:
            code = .backspace
        case 57399...57408:
            guard let digitScalar = Unicode.Scalar(effectiveCodepoint - 57399 + 0x30) else { return nil }
            code = .character(Character(digitScalar))
        case 57409:
            code = .character(".")
        case 57410:
            code = .character("/")
        case 57411:
            code = .character("*")
        case 57412:
            code = .character("-")
        case 57413:
            code = .character("+")
        case 57415:
            code = .character("=")
        case 57416:
            code = .character(",")
        case 57417:
            code = .left
        case 57418:
            code = .right
        case 57419:
            code = .up
        case 57420:
            code = .down
        case 57421:
            code = .pageUp
        case 57422:
            code = .pageDown
        case 57423:
            code = .home
        case 57424:
            code = .end
        case 57426:
            code = .delete
        case 0xE000...0xF8FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD:
            return nil
        default:
            guard let scalar = Unicode.Scalar(effectiveCodepoint) else { return nil }
            code = .character(Character(scalar))
        }

        return .key(TerminalKey(code: code, modifiers: mods))
    }

    private func parseSGRMouse(params: [UInt8], isRelease: Bool) -> TerminalEvent? {
        var nums: [Int] = []
        var current = 0
        var hasDigits = false

        for b in params {
            if b >= 0x30 && b <= 0x39 {
                guard Self.appendDigit(b, to: &current) else { return nil }
                hasDigits = true
            } else if b == 0x3B {
                guard hasDigits else { return nil }
                nums.append(current)
                current = 0
                hasDigits = false
            } else {
                return nil
            }
        }
        if hasDigits {
            nums.append(current)
        }
        guard nums.count == 3 else { return nil }

        let cb = nums[0]
        let x = max(0, nums[1] - 1)
        let y = max(0, nums[2] - 1)

        var mods: TerminalModifiers = []
        if (cb & 4) != 0 { mods.insert(.shift) }
        if (cb & 8) != 0 { mods.insert(.alt) }
        if (cb & 16) != 0 { mods.insert(.control) }

        let isMotion = (cb & 32) != 0
        let isWheel = (cb & 64) != 0
        let btnCode = cb & 3

        if isWheel {
            let button: MouseButton
            switch btnCode {
            case 0: button = .wheelUp
            case 1: button = .wheelDown
            default: return nil
            }
            return .mouse(MouseEvent(button: button, action: .scroll, x: x, y: y, modifiers: mods))
        }

        let button: MouseButton
        switch btnCode {
        case 0: button = .left
        case 1: button = .middle
        case 2: button = .right
        default: button = .none
        }

        let action: MouseAction
        if isRelease {
            action = .release
        } else if isMotion {
            action = button == .none ? .move : .drag
        } else {
            action = .press
        }

        return .mouse(MouseEvent(button: button, action: action, x: x, y: y, modifiers: mods))
    }

    private func parseTwoParams(_ params: [UInt8]) -> (Int?, Int?)? {
        guard !params.isEmpty else { return (nil, nil) }
        var p1: Int?
        var p2: Int?
        var current = 0
        var hasDigits = false
        var inSubparam = false
        var field = 0

        for b in params {
            if b == 0x3B {
                if !inSubparam && hasDigits {
                    if field == 0 { p1 = current }
                    else if field == 1 { p2 = current }
                }
                field += 1
                current = 0
                hasDigits = false
                inSubparam = false
            } else if b == 0x3A {
                if !inSubparam && hasDigits {
                    if field == 0 { p1 = current }
                    else if field == 1 { p2 = current }
                }
                inSubparam = true
            } else if !inSubparam && b >= 0x30 && b <= 0x39 {
                guard Self.appendDigit(b, to: &current) else { return nil }
                hasDigits = true
            }
        }
        if !inSubparam && hasDigits {
            if field == 0 { p1 = current }
            else if field == 1 { p2 = current }
        }
        return (p1, p2)
    }

    private func splitSubparams(_ bytes: [UInt8]) -> [[UInt8]] {
        var result: [[UInt8]] = [[]]
        for b in bytes {
            if b == 0x3A {
                result.append([])
            } else {
                result[result.count - 1].append(b)
            }
        }
        return result
    }

    private func parseDecimal(_ bytes: [UInt8]) -> Int? {
        guard !bytes.isEmpty else { return nil }
        var val = 0
        for b in bytes {
            guard b >= 0x30 && b <= 0x39 else { return nil }
            guard Self.appendDigit(b, to: &val) else { return nil }
        }
        return val
    }

    @inline(__always)
    private static func appendDigit(_ byte: UInt8, to value: inout Int) -> Bool {
        let (multiplied, mulOverflow) = value.multipliedReportingOverflow(by: 10)
        if mulOverflow { return false }
        let (sum, addOverflow) = multiplied.addingReportingOverflow(Int(byte - 0x30))
        if addOverflow { return false }
        value = sum
        return true
    }

    private func decodeModifiers(_ modParam: Int?) -> TerminalModifiers {
        guard let m = modParam, m > 1 else { return [] }
        return TerminalModifiers(rawValue: UInt8((m - 1) & 0x0F))
    }
}
