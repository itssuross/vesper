import Darwin
import Foundation
import VesperCore

@main
public struct VesperCLI {
    public static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let currentDirectory = FileManager.default.currentDirectoryPath
        let homeDirectory = ProcessInfo.processInfo.environment["HOME"]

        let command: CLICommand
        do {
            command = try CLIOptions.parse(
                arguments: arguments,
                currentDirectory: currentDirectory,
                homeDirectory: homeDirectory
            )
        } catch {
            writeStderr("error: \(error)\nTry '\(VesperMetadata.name) --help' for usage.\n")
            Darwin.exit(2)
        }

        switch command {
        case .version:
            print("\(VesperMetadata.name) \(VesperMetadata.version)")

        case .help:
            print(CLIOptions.usageText)

        case .run(let config):
            do {
                try await AppRuntime.run(config: config)
            } catch {
                writeStderr("error: \(error)\n")
                Darwin.exit(1)
            }
        }
    }

    private static func writeStderr(_ message: String) {
        let bytes = Array(message.utf8)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(STDERR_FILENO, base.advanced(by: written), raw.count - written)
                if n > 0 {
                    written += n
                } else if Darwin.errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
