import AppKit
import SwiftUI

enum AgentKind: String, CaseIterable {
    case claude
    case opencode

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .opencode: return "OpenCode"
        }
    }

    var bundleID: String {
        switch self {
        case .claude: return "com.anthropic.claudefordesktop"
        case .opencode: return "ai.opencode.desktop"
        }
    }
}

enum HubTab: String, CaseIterable, Identifiable {
    case main, agents, calendar, clipboard, shortcuts, devices

    var id: String { rawValue }

    var title: String {
        switch self {
        case .main: return "Сейчас"
        case .agents: return "Агенты"
        case .calendar: return "Календарь"
        case .clipboard: return "Буфер"
        case .shortcuts: return "Команды"
        case .devices: return "Устройства"
        }
    }
}

struct AgentSession: Identifiable, Equatable {
    enum Phase: Equatable {
        case working(since: Date)
        case waiting
        case idle(since: Date)
    }

    let id: String
    var agent: AgentKind = .claude
    var project: String
    var phase: Phase
    var lastEvent: Date
    var lastTool: String? = nil
    var host: String? = nil

    var group: String { host ?? agent.bundleID }
}

struct Question: Equatable {
    struct Option: Equatable {
        let label: String
        let detail: String?
    }

    let header: String?
    let text: String
    let options: [Option]
    let multiSelect: Bool
}

enum HookReply {
    case allow
    case allowAlways
    case deny(String?)
    case answer([String: String])
    case passThrough
}

struct PendingRequest: Identifiable {
    enum Kind {
        case permission(tool: String, summary: String, canAlways: Bool)
        case questions([Question])
    }

    let id = UUID()
    let sessionID: String
    var callKey: String = ""
    let project: String
    let kind: Kind
    let createdAt: Date
    var agent: AgentKind = .claude
    var requestID: String? = nil
    var host: String? = nil
    let reply: (HookReply) -> Void
}

struct NowPlaying: Equatable {
    var title: String
    var artist: String
    var sourceBundleID: String?
    var playing: Bool
    var artwork: NSImage?
    var duration: Double
    var elapsed: Double
    var elapsedAt: Date

    static func == (a: NowPlaying, b: NowPlaying) -> Bool {
        a.title == b.title && a.artist == b.artist && a.sourceBundleID == b.sourceBundleID && a.playing == b.playing
            && a.artwork === b.artwork && a.duration == b.duration && a.elapsed == b.elapsed
    }
}

struct RunningTimer: Equatable {
    let total: TimeInterval
    var endsAt: Date
    var pausedRemaining: TimeInterval? = nil

    var isPaused: Bool { pausedRemaining != nil }

    func remaining(at now: Date) -> TimeInterval { pausedRemaining ?? max(0, endsAt.timeIntervalSince(now)) }

    mutating func togglePause(at now: Date = Date()) {
        if let left = pausedRemaining {
            endsAt = now.addingTimeInterval(left)
            pausedRemaining = nil
        } else {
            pausedRemaining = remaining(at: now)
        }
    }
}

struct Usage: Equatable {
    struct Window: Equatable {
        let percent: Double
        let resetsAt: Date?
    }

    var fiveHour: Window?
    var week: Window?
    var updatedAt: Date?
    var days: [DayTokens]
}

struct DayTokens: Equatable, Identifiable {
    let day: Date
    let tokens: Int
    var id: Date { day }
}

struct Battery: Equatable {
    let percent: Int
    let charging: Bool
    let onAC: Bool
}

enum Flash: Equatable {
    case volume(Float, muted: Bool)
    case brightness(Float)
    case charging(Int)
    case agentDone(AgentKind, String)
}

enum Presentation: Equatable {
    case notch
    case compact(Compact)
    case flash(Flash)
    case request(UUID)
    case drop
    case hub

    enum Compact: Equatable {
        case screenRecording
        case voice
        case agents(working: Int, waiting: Int)
        case timer
        case music
        case awake
    }
}

@MainActor
final class IslandModel: ObservableObject {
    @Published var sessions: [String: AgentSession] = [:]
    @Published var requests: [PendingRequest] = []
    @Published var music: NowPlaying?
    @Published var timer: RunningTimer?
    @Published var usage = Usage(days: [])
    @Published var battery: Battery?
    @Published var flash: Flash?
    @Published var hovering = false
    @Published var pinned = false
    @Published var dropTargeting = false
    @Published var shelf: [URL] = []
    @Published var thumbnails: [URL: NSImage] = [:]
    @Published var hubTab: HubTab = .main {
        didSet { if hubTab != oldValue { Sections.refresh(hubTab, model: self) } }
    }
    @Published var clips: [ClipItem] = []
    @Published var calendar = CalendarSnapshot()
    @Published var shortcutNames: [String] = []
    @Published var runningShortcut: String?
    @Published var devices: [DeviceBattery] = []
    @Published var screenRecordingSince: Date?
    @Published var voiceSince: Date?
    @Published var voiceLevels: [Float] = []
    @Published var notice: String?
    @Published var awake: KeepAwake = .off {
        didSet { AwakeAssertion.apply(awake) }
    }

    private var flashTask: Task<Void, Never>?

    var presentation: Presentation {
        if let first = requests.first { return .request(first.id) }
        if dropTargeting { return .drop }
        if hovering || pinned { return .hub }
        if let flash { return .flash(flash) }
        let working = sessions.values.filter { if case .working = $0.phase { return true } else { return false } }.count
        let waiting = sessions.values.filter { $0.phase == .waiting }.count
        if waiting > 0 { return .compact(.agents(working: working, waiting: waiting)) }
        if screenRecordingSince != nil { return .compact(.screenRecording) }
        if voiceSince != nil { return .compact(.voice) }
        if timer != nil { return .compact(.timer) }
        if working > 0 { return .compact(.agents(working: working, waiting: 0)) }
        if music?.playing == true { return .compact(.music) }
        if awake.isOn { return .compact(.awake) }
        return .notch
    }

    var activeAgents: [AgentKind] {
        AgentKind.allCases.filter { agent in
            sessions.values.contains { session in
                guard session.agent == agent else { return false }
                if case .idle = session.phase { return false }
                return true
            }
        }
    }

    static let pinnedHosts = ["dev.bb.desktop", "com.stablyai.orca"]

    var activeHosts: [String] {
        var seen: [String] = []
        for session in sessions.values.sorted(by: { $0.lastEvent > $1.lastEvent }) {
            if case .idle = session.phase { continue }
            if !seen.contains(session.group) { seen.append(session.group) }
        }
        return seen
    }

    var hostGroups: [String] {
        var groups = Self.pinnedHosts.filter { AppIcon.image(for: $0) != nil }
        for group in sessions.values.sorted(by: { $0.lastEvent > $1.lastEvent }).map(\.group) where !groups.contains(group) {
            groups.append(group)
        }
        return groups
    }

    var knownAgents: [AgentKind] {
        AgentKind.allCases.filter { agent in
            AppIcon.image(for: agent.bundleID) != nil || sessions.values.contains { $0.agent == agent }
        }
    }

    var oldestWorkingStart: Date? {
        sessions.values.compactMap { if case .working(let s) = $0.phase { return s } else { return nil } }.min()
    }

    func show(_ next: Flash, for seconds: Double = 1.6) {
        flash = next
        flashTask?.cancel()
        flashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.flash = nil
        }
    }

    func resolve(_ id: UUID, with reply: HookReply) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        let request = requests.remove(at: index)
        request.reply(reply)
        if var session = sessions[request.sessionID], requests.allSatisfy({ $0.sessionID != request.sessionID }) {
            session.phase = .working(since: Date())
            sessions[request.sessionID] = session
        }
    }

    func discard(_ id: UUID) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        let request = requests.remove(at: index)
        if var session = sessions[request.sessionID], requests.allSatisfy({ $0.sessionID != request.sessionID }) {
            session.phase = .working(since: Date())
            sessions[request.sessionID] = session
        }
    }

    func expireSessions(now: Date = Date()) {
        for (id, session) in sessions {
            let quiet = now.timeIntervalSince(session.lastEvent)
            if quiet > 86_400 {
                sessions[id] = nil
            } else if case .working = session.phase, quiet > 900 {
                sessions[id]?.phase = .idle(since: now)
            }
        }
    }

    func note(_ text: String) {
        notice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.notice == text { self?.notice = nil }
        }
    }

    func reloadShelf() {
        shelf = Shelf.load()
        thumbnails = thumbnails.filter { shelf.contains($0.key) }
        for url in shelf where thumbnails[url] == nil {
            Shelf.thumbnail(for: url, height: 56) { image in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { [weak self] in
                        if let image { self?.thumbnails[url] = image }
                    }
                }
            }
        }
    }

    func keepAwake(hours: Int?) {
        switch hours {
        case nil: awake = .forever
        case 0?: awake = .off
        case let value?: awake = .until(Date().addingTimeInterval(TimeInterval(value * 3600)), hours: value)
        }
    }

    func startTimer(minutes: Int) {
        timer = RunningTimer(total: TimeInterval(minutes * 60), endsAt: Date().addingTimeInterval(TimeInterval(minutes * 60)))
    }
}
