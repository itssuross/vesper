import CoreServices
import Dispatch

public enum SpotlightSearch {
    public static func escapeQueryValue(_ raw: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(raw.count)
        for char in raw {
            switch char {
            case "\\":
                escaped.append("\\\\")
            case "\"":
                escaped.append("\\\"")
            case "'":
                escaped.append("\\'")
            default:
                escaped.append(char)
            }
        }
        return escaped
    }

    public static func buildFilenamePredicate(matching query: String) -> String {
        let escaped = escapeQueryValue(query)
        return "kMDItemFSName == \"*\(escaped)*\"cd"
    }

    public static func search(
        query: String,
        scopePaths: [String],
        maxResults: Int = 200
    ) async -> [String] {
        guard !query.isEmpty, maxResults > 0 else { return [] }
        let predicate = buildFilenamePredicate(matching: query)
        return await execute(predicate: predicate, scopePaths: scopePaths, maxResults: maxResults)
    }

    public static func execute(
        predicate: String,
        scopePaths: [String],
        maxResults: Int = 200
    ) async -> [String] {
        guard !predicate.isEmpty, maxResults > 0 else { return [] }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let mdQuery = MDQueryCreate(kCFAllocatorDefault, predicate as CFString, nil, nil) else {
                    continuation.resume(returning: [])
                    return
                }

                if !scopePaths.isEmpty {
                    MDQuerySetSearchScope(mdQuery, scopePaths as CFArray, 0)
                }
                MDQuerySetMaxCount(mdQuery, maxResults)

                // Synchronous MDQuery execution on a GCD queue avoids NSMetadataQuery's RunLoop requirement.
                guard MDQueryExecute(mdQuery, CFOptionFlags(kMDQuerySynchronous.rawValue)) else {
                    continuation.resume(returning: [])
                    return
                }

                let count = min(MDQueryGetResultCount(mdQuery), maxResults)
                var results: [String] = []
                results.reserveCapacity(count)

                for index in 0..<count {
                    guard let rawItem = MDQueryGetResultAtIndex(mdQuery, index) else { continue }
                    let item = Unmanaged<MDItem>.fromOpaque(rawItem).takeUnretainedValue()
                    if let path = MDItemCopyAttribute(item, kMDItemPath) as? String {
                        results.append(path)
                    }
                }

                continuation.resume(returning: results)
            }
        }
    }
}
