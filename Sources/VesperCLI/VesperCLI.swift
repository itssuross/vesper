import VesperCore

@main
public struct VesperCLI {
    public static func main() {
        let args = CommandLine.arguments.dropFirst()

        if args.contains("--version") || args.contains("-v") {
            print("\(VesperMetadata.name) \(VesperMetadata.version)")
            return
        }

        if args.contains("--help") || args.contains("-h") {
            printUsage()
            return
        }

        printUsage()
    }

    private static func printUsage() {
        print(
            """
            Usage: \(VesperMetadata.name) [options] [path]

            Options:
              -v, --version    Print version information
              -h, --help       Show this help message
            """
        )
    }
}
