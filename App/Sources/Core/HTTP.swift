import Foundation
import os

let log = Logger(subsystem: "com.nimaa.hidara", category: "app")

/// A line in the app's own log file (Documents/hidara-log.txt, capped), which CI collects with the screenshots.
func trace(_ line: String) {
    log.info("\(line, privacy: .public)")
    let stamp = ISO8601DateFormatter().string(from: Date())
    traceQueue.async {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("hidara-log.txt")
        let data = Data("\(stamp) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            if handle.offsetInFile > 512_000 { handle.truncateFile(atOffset: 0) }
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

private let traceQueue = DispatchQueue(label: "hidara.trace")

struct HTTPError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    /// A short-deadline session, for lookups that are no use when late (lyrics, fallbacks).
    static let quick: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 7
        config.timeoutIntervalForResource = 9
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, headers: [String: String] = [:], session: URLSession = HTTP.session) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func json(_ url: URL, headers: [String: String] = [:], session: URLSession = HTTP.session) async -> JSON? {
        guard case let (data, status)? = try? await get(url, headers: headers, session: session), (200..<300).contains(status) else { return nil }
        let parsed = JSON.parse(data)
        return parsed.exists ? parsed : nil
    }

    static func post(_ url: URL, body: Any, headers: [String: String] = [:], session: URLSession = HTTP.session) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

extension URL {
    /// Builds a URL with query items, leaving out nil values.
    static func make(_ base: String, _ query: [(String, String?)]) -> URL {
        var components = URLComponents(string: base)!
        let items = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
        if !items.isEmpty { components.queryItems = (components.queryItems ?? []) + items }
        // "+" is legal in a query but servers read it as a space
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfBlank: String? { trimmed.isEmpty ? nil : self }

    func regexFirst(_ pattern: String, group: Int = 1, options: NSRegularExpression.Options = []) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(startIndex..., in: self)
        guard let match = regex.firstMatch(in: self, range: range), match.numberOfRanges > group,
              let r = Range(match.range(at: group), in: self) else { return nil }
        return String(self[r])
    }

    func regexMatches(_ pattern: String, options: NSRegularExpression.Options = []) -> Bool {
        range(of: pattern, options: options.contains(.caseInsensitive) ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }

    func regexReplace(_ pattern: String, with template: String, options: NSRegularExpression.Options = []) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        return regex.stringByReplacingMatches(in: self, range: NSRange(startIndex..., in: self), withTemplate: template)
    }
}

func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
