import Foundation

enum UsageSource {
    static func limits() async -> (Usage.Window?, Usage.Window?)? {
        guard let token = oauthToken() else { return nil }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            Log.write("usage: request failed")
            return nil
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            Log.write("usage: http \(status)")
            return nil
        }
        return (window(json["five_hour"]), window(json["seven_day"]))
    }

    private static func window(_ raw: Any?) -> Usage.Window? {
        guard let raw = raw as? [String: Any], let percent = raw["utilization"] as? Double else { return nil }
        let resets = (raw["resets_at"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        return Usage.Window(percent: percent, resetsAt: resets)
    }

    private static func oauthToken() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        let errors = Pipe()
        process.standardOutput = pipe
        process.standardError = errors
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            Log.write("usage: keychain read failed, status \(process.terminationStatus): \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        guard process.terminationStatus == 0,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any] else { return nil }
        return oauth["accessToken"] as? String
    }

}

final class TokenLedger: @unchecked Sendable {
    static let shared = TokenLedger()

    struct Scan {
        var requests: [String: (day: Date, tokens: Int)] = [:]
        var anonymous: [Date: Int] = [:]
    }

    private struct Entry {
        let modified: Date
        let size: Int
        let scan: Scan
    }

    private var cache: [String: Entry] = [:]
    private let lock = NSLock()

    func daily(days: Int = 14, now: Date = Date()) -> [DayTokens] {
        lock.lock()
        defer { lock.unlock() }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [] }
        var totals: [Date: Int] = [:]
        var seen = Set<String>()
        var live = Set<String>()
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects")
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)

        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "jsonl",
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  let modified = values.contentModificationDate, modified >= first else { continue }
            let size = values.fileSize ?? 0
            live.insert(url.path)
            var entry = cache[url.path]
            if entry?.modified != modified || entry?.size != size {
                entry = Entry(modified: modified, size: size, scan: Self.scan(url, calendar: calendar))
                cache[url.path] = entry
            }
            guard let scan = entry?.scan else { continue }
            for (day, tokens) in scan.anonymous where day >= first { totals[day, default: 0] += tokens }
            for (request, usage) in scan.requests where usage.day >= first && seen.insert(request).inserted {
                totals[usage.day, default: 0] += usage.tokens
            }
        }
        cache = cache.filter { live.contains($0.key) }
        return (0..<days).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: first).map { DayTokens(day: $0, tokens: totals[$0] ?? 0) }
        }
    }

    static func scan(_ url: URL, calendar: Calendar) -> Scan {
        var result = Scan()
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return result }
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let end = base + raw.count
            var cursor = base
            while let hit = find("\"usage\":{\"input_tokens\":", from: cursor, to: end) {
                let lineEnd = memchr(hit, 0x0A, end - hit).map { UnsafeRawPointer($0) } ?? end
                cursor = lineEnd
                let window = min(lineEnd, hit + 600)
                let tokens = ["\"input_tokens\":", "\"cache_creation_input_tokens\":", "\"output_tokens\":"]
                    .reduce(0) { $0 + (number(after: $1, from: hit, to: window) ?? 0) }
                guard let stamp = string(after: "\"timestamp\":\"", from: hit, to: lineEnd).flatMap(parseStamp) else { continue }
                let day = calendar.startOfDay(for: stamp)
                if let request = string(after: "\"requestId\":\"", from: hit, to: lineEnd) {
                    if result.requests[request] == nil { result.requests[request] = (day, tokens) }
                } else {
                    result.anonymous[day, default: 0] += tokens
                }
            }
        }
        return result
    }

    private static func find(_ needle: String, from: UnsafeRawPointer, to: UnsafeRawPointer) -> UnsafeRawPointer? {
        guard from < to else { return nil }
        return needle.utf8CString.withUnsafeBufferPointer { bytes in
            memmem(from, to - from, bytes.baseAddress!, bytes.count - 1).map { UnsafeRawPointer($0) }
        }
    }

    private static func number(after key: String, from: UnsafeRawPointer, to: UnsafeRawPointer) -> Int? {
        guard var p = find(key, from: from, to: to).map({ $0 + key.utf8.count }) else { return nil }
        var value = 0, digits = 0
        while p < to, case let byte = p.load(as: UInt8.self), byte >= 0x30, byte <= 0x39 {
            value = value * 10 + Int(byte - 0x30)
            digits += 1
            p += 1
        }
        return digits > 0 ? value : nil
    }

    private static func string(after key: String, from: UnsafeRawPointer, to: UnsafeRawPointer) -> String? {
        guard let start = find(key, from: from, to: to).map({ $0 + key.utf8.count }),
              let close = memchr(start, 0x22, min(80, to - start)) else { return nil }
        return String(decoding: UnsafeRawBufferPointer(start: start, count: UnsafeRawPointer(close) - start), as: UTF8.self)
    }

    private static func parseStamp(_ text: String) -> Date? {
        ISO8601DateFormatter.fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}

extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
