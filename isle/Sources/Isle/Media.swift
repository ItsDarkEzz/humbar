import AppKit

final class MediaWatcher {
    private var process: Process?
    private var buffer = Data()
    private let onChange: (NowPlaying?) -> Void
    private var current: [String: Any] = [:]

    init(onChange: @escaping (NowPlaying?) -> Void) {
        self.onChange = onChange
    }

    static var binary: URL? {
        let candidates = [
            ProcessInfo.processInfo.environment["ISLE_MEDIA_CONTROL"].map(URL.init(fileURLWithPath:)),
            Bundle.main.resourceURL?.appendingPathComponent("media-control/bin/media-control"),
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../Resources/media-control/bin/media-control"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func start() {
        guard let binary = Self.binary else { return }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["stream", "--no-diff", "--debounce=80"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        buffer = Data()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { self?.consume(chunk) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self?.start() }
        }
        try? process.run()
        self.process = process
    }

    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
    }

    static func send(_ command: String) {
        guard let binary else { return }
        let process = Process()
        process.executableURL = binary
        process.arguments = [command]
        try? process.run()
    }

    private func consume(_ chunk: Data) {
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let payload = json["payload"] as? [String: Any] else { continue }
            current = payload
            onChange(Self.parse(payload))
        }
    }

    static func parse(_ payload: [String: Any]) -> NowPlaying? {
        guard let title = payload["title"] as? String, !title.isEmpty else { return nil }
        let artwork = (payload["artworkData"] as? String).flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:))
        let stamp = (payload["timestamp"] as? String).flatMap { ISO8601DateFormatter.fractional.date(from: $0) } ?? Date()
        return NowPlaying(
            title: title,
            artist: payload["artist"] as? String ?? "",
            sourceBundleID: payload["parentApplicationBundleIdentifier"] as? String ?? payload["bundleIdentifier"] as? String,
            playing: payload["playing"] as? Bool ?? false,
            artwork: artwork,
            duration: payload["duration"] as? Double ?? 0,
            elapsed: payload["elapsedTime"] as? Double ?? 0,
            elapsedAt: stamp
        )
    }
}
