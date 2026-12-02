import Darwin

public struct ErrnoError: Error, Sendable, Equatable, CustomStringConvertible {
    public let code: Int32

    public init(_ code: Int32) {
        self.code = code
    }

    public var description: String {
        var buffer = [CChar](repeating: 0, count: 256)
        if strerror_r(code, &buffer, buffer.count) == 0 {
            let message = buffer.withUnsafeBytes { raw -> String in
                let utf8 = raw.prefix { $0 != 0 }
                return String(decoding: utf8, as: UTF8.self)
            }
            if !message.isEmpty {
                return "\(message) (errno \(code))"
            }
        }
        return "Unknown error (errno \(code))"
    }
}
