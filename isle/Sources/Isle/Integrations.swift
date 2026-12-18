import AppKit

struct AgentIntegration: Identifiable {
    enum Method {
        case hooks(file: String, spec: HookSpec)
        case openCode
        case hermes
    }

    let agent: AgentKind
    let method: Method
    let binaries: [String]
    let configDir: String
    let answersOnIsland: Bool
    let note: String

    var id: String { agent.rawValue }

    private static func home(_ path: String) -> URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path) }

    static let all: [AgentIntegration] = [
        AgentIntegration(agent: .claude, method: .hooks(file: ".claude/settings.json", spec: .claude), binaries: ["claude"], configDir: ".claude",
                         answersOnIsland: true, note: "HTTP-хуки в ~/.claude/settings.json"),
        AgentIntegration(agent: .codex, method: .hooks(file: ".codex/hooks.json", spec: HookSpec(events: [
            ("SessionStart", 10), ("UserPromptSubmit", 10), ("PreToolUse", 10), ("PostToolUse", 10),
            ("PermissionRequest", 310), ("Stop", 10), ("SessionEnd", 10),
        ], delivery: .command(agent: .codex), shape: .claude)), binaries: ["codex"], configDir: ".codex",
                         answersOnIsland: true, note: "Хуки в ~/.codex/hooks.json"),
        AgentIntegration(agent: .qwen, method: .hooks(file: ".qwen/settings.json", spec: HookSpec(events: HookSpec.claude.events, delivery: .http(path: "/hook/qwen"), shape: .claude)),
                         binaries: ["qwen"], configDir: ".qwen", answersOnIsland: true, note: "HTTP-хуки в ~/.qwen/settings.json"),
        AgentIntegration(agent: .copilot, method: .hooks(file: ".copilot/hooks/isle.json", spec: HookSpec(events: [
            ("sessionStart", 10), ("userPromptSubmitted", 10), ("preToolUse", 10), ("postToolUse", 10),
            ("permissionRequest", 300), ("notification", 10), ("agentStop", 10), ("sessionEnd", 10),
        ], delivery: .command(agent: .copilot), shape: .copilot, header: ["version": 1])), binaries: ["copilot"], configDir: ".copilot",
                         answersOnIsland: true, note: "Отдельный файл ~/.copilot/hooks/isle.json"),
        AgentIntegration(agent: .gemini, method: .hooks(file: ".gemini/settings.json", spec: HookSpec(events: [
            ("SessionStart", 10000), ("BeforeAgent", 10000), ("BeforeTool", 10000), ("AfterTool", 10000),
            ("Notification", 10000), ("AfterAgent", 10000), ("SessionEnd", 10000),
        ], delivery: .command(agent: .gemini), shape: .claude, matcher: false)), binaries: ["gemini"], configDir: ".gemini",
                         answersOnIsland: false, note: "Хуки в ~/.gemini/settings.json. Gemini не даёт хукам отвечать на запросы"),
        AgentIntegration(agent: .droid, method: .hooks(file: ".factory/settings.json", spec: HookSpec(events: [
            ("SessionStart", 10), ("UserPromptSubmit", 10), ("PreToolUse", 10), ("PostToolUse", 10),
            ("Notification", 10), ("Stop", 10), ("SessionEnd", 10),
        ], delivery: .command(agent: .droid), shape: .claude)), binaries: ["droid"], configDir: ".factory",
                         answersOnIsland: false, note: "Хуки в ~/.factory/settings.json. У Droid нет события запроса разрешения"),
        AgentIntegration(agent: .cursor, method: .hooks(file: ".cursor/hooks.json", spec: HookSpec(events: [
            ("sessionStart", 10), ("beforeSubmitPrompt", 10), ("preToolUse", 10), ("postToolUse", 10), ("stop", 10), ("sessionEnd", 10),
        ], delivery: .command(agent: .cursor), shape: .flat, header: ["version": 1])), binaries: ["cursor-agent", "cursor"], configDir: ".cursor",
                         answersOnIsland: false, note: "Хуки в ~/.cursor/hooks.json. Агент в редакторе Cursor, CLI их пока может не читать"),
        AgentIntegration(agent: .hermes, method: .hermes, binaries: ["hermes"], configDir: ".hermes",
                         answersOnIsland: false, note: "Хуки в ~/.hermes/config.yaml. Hermes один раз спросит согласие на каждый хук"),
        AgentIntegration(agent: .opencode, method: .openCode, binaries: ["opencode"], configDir: ".config/opencode",
                         answersOnIsland: true, note: "Плагин в ~/.config/opencode/plugins"),
    ]

    private static let binaryFolders = ["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin", "~/.npm-global/bin", "~/.bun/bin",
                                        "~/.cargo/bin", "~/.opencode/bin", "~/.hermes/bin", "~/.volta/bin", "~/bin"]

    var installed: Bool {
        if FileManager.default.fileExists(atPath: Self.home(configDir).path) { return true }
        if !agent.bundleID.isEmpty, NSWorkspace.shared.urlForApplication(withBundleIdentifier: agent.bundleID) != nil { return true }
        return binaries.contains { name in
            Self.binaryFolders.contains { folder in
                FileManager.default.isExecutableFile(atPath: (folder as NSString).expandingTildeInPath + "/" + name)
            }
        }
    }

    private var hooks: ClaudeHooks? {
        guard case .hooks(let file, let spec) = method else { return nil }
        return ClaudeHooks(file: Self.home(file), token: HookTokens.isle, accepted: HookTokens.accepted, spec: spec)
    }

    var connected: Bool {
        switch method {
        case .hooks: return hooks?.connected ?? false
        case .openCode: return OpenCodeBridge.connected
        case .hermes: return HermesHooks.connected
        }
    }

    func connect() throws {
        switch method {
        case .hooks: try hooks?.connect()
        case .openCode: try OpenCodeBridge.connect()
        case .hermes: try HermesHooks.connect()
        }
    }

    func disconnect() throws {
        switch method {
        case .hooks: try hooks?.disconnect()
        case .openCode: try OpenCodeBridge.disconnect()
        case .hermes: try HermesHooks.disconnect()
        }
    }
}

enum HermesHooks {
    nonisolated(unsafe) static var file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".hermes/config.yaml")
    static let events = ["on_session_start", "pre_llm_call", "pre_tool_call", "post_tool_call", "agent_loop_stopped", "on_session_end"]

    static var snippet: String {
        var lines = ["# isle-begin", "hooks:"]
        for event in events {
            lines.append("  \(event):")
            lines.append("    - command: \"\(HookBridge.command(.hermes, event).replacingOccurrences(of: "\"", with: "\\\""))\"")
            lines.append("      timeout: 10")
        }
        lines.append("# isle-end")
        return lines.joined(separator: "\n") + "\n"
    }

    private static var text: String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }

    static var connected: Bool { text.contains("isle-hook") && HookBridge.installed }

    static var hasOwnHooks: Bool {
        text.components(separatedBy: "\n").contains { $0.hasPrefix("hooks:") } && !text.contains("# isle-begin")
    }

    static func connect() throws {
        try HookBridge.install()
        guard !connected else { return }
        guard !hasOwnHooks else {
            throw SettingsError("В ~/.hermes/config.yaml уже есть раздел hooks. Скопируйте настройку кнопкой ниже и добавьте события в него вручную")
        }
        var current = text
        if FileManager.default.fileExists(atPath: file.path) {
            try Backup.copy(file)
        } else {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if !current.isEmpty, !current.hasSuffix("\n") { current += "\n" }
        try (current + snippet).write(to: file, atomically: true, encoding: .utf8)
    }

    static func disconnect() throws {
        var current = text
        guard let start = current.range(of: "# isle-begin"), let end = current.range(of: "# isle-end\n", range: start.upperBound..<current.endIndex) else { return }
        try Backup.copy(file)
        current.removeSubrange(start.lowerBound..<end.upperBound)
        try current.write(to: file, atomically: true, encoding: .utf8)
    }
}
