import AppKit
import ServiceManagement
import SwiftUI

enum HookTokens {
    static let isleFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Isle/hook-token")
    static let humbarFile = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Humbar/hook-token")

    static var isle: String? {
        if let saved = read(isleFile) { return saved }
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        do {
            try FileManager.default.createDirectory(at: isleFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try token.write(to: isleFile, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: isleFile.path)
        } catch {
            return nil
        }
        return read(isleFile)
    }

    static var accepted: Set<String> {
        var tokens = Set<String>()
        if let isle { tokens.insert(isle) }
        if let humbar = read(humbarFile) { tokens.insert(humbar) }
        return tokens
    }

    private static func read(_ url: URL) -> String? {
        let value = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}

enum Backup {
    static func copy(_ file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let folder = file.deletingLastPathComponent()
        let base = file.lastPathComponent + ".isle-backup-\(Int(Date().timeIntervalSince1970))"
        var copy = folder.appendingPathComponent(base)
        var index = 2
        while FileManager.default.fileExists(atPath: copy.path) {
            copy = folder.appendingPathComponent("\(base)-\(index)")
            index += 1
        }
        try FileManager.default.copyItem(at: file, to: copy)
    }
}

struct SettingsError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct HookSpec {
    enum Delivery { case http(path: String), command(agent: AgentKind) }
    enum Shape { case claude, flat, copilot }

    let events: [(name: String, timeout: Int)]
    let delivery: Delivery
    let shape: Shape
    var matcher = true
    var header: [String: Any] = [:]

    static let claude = HookSpec(events: [
        ("SessionStart", 5), ("UserPromptSubmit", 5), ("PreToolUse", 5), ("PostToolUse", 5),
        ("PermissionRequest", 310), ("Notification", 5), ("Stop", 5), ("SessionEnd", 5),
    ], delivery: .http(path: "/hook"), shape: .claude)
}

enum HookBridge {
    static let script = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Isle/isle-hook")

    static func command(_ agent: AgentKind, _ event: String) -> String {
        "'\(script.path)' \(agent.rawValue) \(event)"
    }

    static func install() throws {
        let body = """
        #!/bin/sh
        # Forwards an agent hook event to the Isle island. Prints Isle's answer, or nothing when Isle is not running.
        TOKEN=$(cat "$HOME/Library/Application Support/Isle/hook-token" 2>/dev/null) || exit 0
        URL="http://127.0.0.1:47431/hook/$1"
        [ -n "$2" ] && URL="$URL?event=$2"
        /usr/bin/curl -s -m 320 -X POST -H "Content-Type: application/json" -H "X-Humbar-Token: $TOKEN" --data-binary @- "$URL" 2>/dev/null
        exit 0

        """
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    }

    static var installed: Bool { FileManager.default.isExecutableFile(atPath: script.path) }
}

struct ClaudeHooks {
    static let url = "http://127.0.0.1:47431/hook"

    let file: URL
    let token: String?
    let accepted: Set<String>
    var spec: HookSpec = .claude

    static var live: ClaudeHooks {
        ClaudeHooks(file: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json"), token: HookTokens.isle, accepted: HookTokens.accepted)
    }

    private func load() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        guard let data = try? Data(contentsOf: file),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw SettingsError("Не удалось разобрать \(file.path). Файл не изменён: проверьте, что в нём корректный JSON")
        }
        return json
    }

    private func handlers(of entry: [String: Any]) -> [[String: Any]] {
        spec.shape == .claude ? (entry["hooks"] as? [[String: Any]] ?? []) : [entry]
    }

    private func isIsland(_ hook: [String: Any]) -> Bool {
        if (hook["url"] as? String)?.hasPrefix(Self.url) == true { return true }
        let command = (hook["command"] as? String) ?? (hook["bash"] as? String) ?? ""
        return command.contains("isle-hook")
    }

    private func isLive(_ hook: [String: Any]) -> Bool {
        guard isIsland(hook) else { return false }
        if hook["url"] != nil { return accepted.contains((hook["headers"] as? [String: String])?["X-Humbar-Token"] ?? "") }
        return HookBridge.installed
    }

    private func handler(for event: (name: String, timeout: Int)) -> [String: Any] {
        switch (spec.delivery, spec.shape) {
        case (.http(let path), _):
            return ["type": "http", "url": "http://127.0.0.1:47431" + path, "timeout": event.timeout, "headers": ["X-Humbar-Token": token ?? ""]]
        case (.command(let agent), .copilot):
            return ["type": "command", "bash": HookBridge.command(agent, event.name), "timeoutSec": event.timeout]
        case (.command(let agent), .flat):
            return ["command": HookBridge.command(agent, event.name), "timeout": event.timeout]
        case (.command(let agent), .claude):
            return ["type": "command", "command": HookBridge.command(agent, event.name), "timeout": event.timeout]
        }
    }

    private func entry(for event: (name: String, timeout: Int)) -> [String: Any] {
        guard spec.shape == .claude else { return handler(for: event) }
        var entry: [String: Any] = ["hooks": [handler(for: event)]]
        if spec.matcher { entry["matcher"] = "*" }
        return entry
    }

    var connected: Bool {
        guard let settings = try? load(), let all = settings["hooks"] as? [String: Any] else { return false }
        return spec.events.allSatisfy { event in
            (all[event.name] as? [[String: Any]] ?? []).contains { handlers(of: $0).contains(where: isLive) }
        }
    }

    func connect() throws {
        if case .http = spec.delivery, token == nil { throw SettingsError("Не удалось сохранить токен Isle в Application Support") }
        if case .command = spec.delivery { try HookBridge.install() }
        var settings = try load()
        guard !connected else { return }
        try backup()
        for (key, value) in spec.header where settings[key] == nil { settings[key] = value }
        var all = settings["hooks"] as? [String: Any] ?? [:]
        for event in spec.events {
            var list = pruned(all[event.name] as? [[String: Any]] ?? [], keep: isLive)
            if !list.contains(where: { handlers(of: $0).contains(where: isLive) }) { list.append(entry(for: event)) }
            all[event.name] = list
        }
        settings["hooks"] = all
        try write(settings)
    }

    func disconnect() throws {
        var settings = try load()
        guard var all = settings["hooks"] as? [String: Any] else { return }
        try backup()
        for event in spec.events {
            let list = pruned(all[event.name] as? [[String: Any]] ?? [], keep: { _ in false })
            all[event.name] = list.isEmpty ? nil : list
        }
        settings["hooks"] = all
        try write(settings)
    }

    private func pruned(_ entries: [[String: Any]], keep: ([String: Any]) -> Bool) -> [[String: Any]] {
        entries.compactMap { entry in
            if spec.shape != .claude { return !isIsland(entry) || keep(entry) ? entry : nil }
            let kept = handlers(of: entry).filter { !isIsland($0) || keep($0) }
            if kept.isEmpty { return nil }
            var entry = entry
            entry["hooks"] = kept
            return entry
        }
    }

    private func backup() throws { try Backup.copy(file) }

    private func write(_ settings: [String: Any]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file, options: .atomic)
    }
}

enum OpenCodeBridge {
    static let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/opencode/plugins")
    static let file = folder.appendingPathComponent("isle.js")
    static let humbar = folder.appendingPathComponent("humbar.js")

    static var viaHumbar: Bool {
        guard let text = try? String(contentsOf: humbar, encoding: .utf8) else { return false }
        return HookTokens.accepted.contains { text.contains("\"\($0)\"") }
    }

    static var connected: Bool { FileManager.default.fileExists(atPath: file.path) || viaHumbar }

    static func connect() throws {
        guard !connected else { return }
        guard let token = HookTokens.isle else { throw SettingsError("Не удалось сохранить токен Isle в Application Support") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try plugin(token: token).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func disconnect() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        if FileManager.default.fileExists(atPath: humbar.path) {
            let parked = folder.appendingPathComponent("humbar.js.disabled-by-isle")
            if FileManager.default.fileExists(atPath: parked.path) { try FileManager.default.removeItem(at: parked) }
            try FileManager.default.moveItem(at: humbar, to: parked)
        }
    }

    static func plugin(token: String) -> String {
        """
        // Isle island bridge for OpenCode. Remove it in Isle settings or delete this file.
        const HOOK = "http://127.0.0.1:47431/hook/opencode";
        const TOKEN = "\(token)";

        async function post(body, ms) {
          try {
            const res = await fetch(HOOK, {
              method: "POST",
              headers: { "Content-Type": "application/json", "X-Humbar-Token": TOKEN },
              body: JSON.stringify(body),
              signal: AbortSignal.timeout(ms),
            });
            const text = await res.text();
            return text ? JSON.parse(text) : null;
          } catch {
            return null;
          }
        }

        export const IsleIsland = async ({ client, directory, serverUrl }) => {
          const base = (sessionID, name, extra = {}) => ({ session_id: sessionID, hook_event_name: name, cwd: directory, ...extra });
          const local = (path) => {
            const url = new URL(path, serverUrl);
            url.searchParams.set("directory", directory);
            return url;
          };

          async function permission(p) {
            const always = p.always ?? [];
            const reply = await post(base(p.sessionID, "PermissionRequest", {
              request_id: p.id,
              tool_name: p.permission,
              tool_input: { command: (p.patterns ?? []).join(" "), description: p.metadata?.description ?? null },
              permission_suggestions: always.length
                ? [{ type: "addRules", rules: always.map((rule) => ({ toolName: p.permission, ruleContent: rule })), behavior: "allow", destination: "session" }]
                : [],
            }), 300000);
            const decision = reply?.hookSpecificOutput?.decision;
            if (!decision) return;
            const response = decision.behavior === "deny" ? "reject" : decision.updatedPermissions?.length ? "always" : "once";
            try {
              await client.postSessionIdPermissionsPermissionId({ path: { id: p.sessionID, permissionID: p.id }, body: { response } });
            } catch {
              await fetch(local(`/permission/${p.id}/reply`), {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify({ reply: response, message: decision.message }),
              }).catch(() => {});
            }
          }

          async function question(p) {
            const questions = (p.questions ?? []).map((q) => ({
              question: q.question, header: q.header, options: q.options ?? [], multiSelect: !!q.multiple,
            }));
            const reply = await post(base(p.sessionID, "PermissionRequest", {
              request_id: p.id, tool_name: "AskUserQuestion", tool_input: { questions },
            }), 300000);
            const decision = reply?.hookSpecificOutput?.decision;
            if (!decision) return;
            if (decision.behavior === "deny") {
              await fetch(local(`/question/${p.id}/reject`), { method: "POST" }).catch(() => {});
              return;
            }
            const given = decision.updatedInput?.answers ?? {};
            const answers = questions.map((q) => {
              const text = given[q.question] ?? "";
              return q.multiSelect ? text.split(", ").filter(Boolean) : text ? [text] : [];
            });
            await fetch(local(`/question/${p.id}/reply`), {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({ answers }),
            }).catch(() => {});
          }

          return {
            "tool.execute.before": async (input, output) => {
              void post(base(input.sessionID, "PreToolUse", { tool_name: input.tool, tool_input: output?.args ?? {} }), 2000);
            },
            event: async ({ event }) => {
              const p = event.properties ?? {};
              switch (event.type) {
                case "session.status":
                  if (p.status?.type === "busy") void post(base(p.sessionID, "UserPromptSubmit"), 2000);
                  break;
                case "session.idle":
                  void post(base(p.sessionID, "Stop"), 2000);
                  break;
                case "session.deleted":
                  void post(base(p.info?.id ?? p.sessionID, "SessionEnd"), 2000);
                  break;
                case "permission.asked":
                  void permission(p);
                  break;
                case "question.asked":
                  void question(p);
                  break;
                case "permission.replied":
                case "question.replied":
                case "question.rejected":
                  void post(base(p.sessionID, "PermissionResolved", { request_id: p.requestID ?? p.permissionID ?? p.id }), 2000);
                  break;
              }
            },
          };
        };

        """
    }
}

@MainActor
final class SettingsController: NSObject, NSWindowDelegate {
    static let shared = SettingsController()
    private var window: NSWindow?
    private var closing = false
    private static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)

    func capture(pane: String) {
        UserDefaults.standard.set(pane, forKey: "settings.debugPane")
        window?.orderOut(nil)
        window = nil
        show()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard let view = self.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/isle-settings.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            UserDefaults.standard.removeObject(forKey: "settings.debugPane")
        }
    }

    var onShow: (() -> Void)?

    func prepare() {
        guard window == nil else { return }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Настройки Isle"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.delegate = self
        window.contentView = NSHostingView(rootView: SettingsView())
        window.contentView?.layoutSubtreeIfNeeded()
        window.center()
        self.window = window
    }

    func show() {
        onShow?()
        prepare()
        guard let window else { return }
        if window.isVisible, !closing {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            self.present(window)
        }
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func present(_ window: NSWindow) {
        closing = false
        let final = window.frame
        window.alphaValue = 0
        if !reduceMotion { window.setFrameOrigin(NSPoint(x: final.minX, y: final.minY + 28)) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.2 : 0.32
            context.timingFunction = Self.ease
            window.animator().alphaValue = 1
            if !reduceMotion { window.animator().setFrameOrigin(final.origin) }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !closing else { return false }
        closing = true
        let final = sender.frame
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduceMotion ? 0.16 : 0.22
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            sender.animator().alphaValue = 0
            if !reduceMotion { sender.animator().setFrameOrigin(NSPoint(x: final.minX, y: final.minY + 20)) }
        } completionHandler: {
            MainActor.assumeIsolated {
                sender.orderOut(nil)
                sender.setFrameOrigin(final.origin)
                sender.alphaValue = 1
                self.closing = false
            }
        }
        return false
    }
}

struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case island = "Остров"
        case alerts = "Оповещения"
        case music = "Музыка"
        case agents = "ИИ-агенты"
        case shelf = "Полка и буфер"
        case timer = "Таймер"
        case system = "Система"

        var id: String { rawValue }

        var app: String? {
            switch self {
            case .music: return "com.apple.Music"
            case .agents: return "com.apple.Terminal"
            case .shelf: return "com.apple.finder"
            case .timer: return "com.apple.clock"
            case .system: return "com.apple.systempreferences"
            default: return nil
            }
        }

        var symbol: String {
            switch self {
            case .island: return "menubar.rectangle"
            case .alerts: return "bell.badge.fill"
            case .music: return "music.note"
            case .agents: return "terminal.fill"
            case .shelf: return "tray.full.fill"
            case .timer: return "timer"
            case .system: return "gearshape.fill"
            }
        }

        var color: Color {
            switch self {
            case .island: return Color(white: 0.15)
            case .alerts: return .red
            case .music: return .pink
            case .agents: return Color(red: 0.85, green: 0.47, blue: 0.34)
            case .shelf: return .blue
            case .timer: return .orange
            case .system: return .gray
            }
        }
    }

    @State private var pane: Pane? = Pane.allCases.first { $0.rawValue == UserDefaults.standard.string(forKey: "settings.debugPane") } ?? .island

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { pane in
                Label {
                    Text(pane.rawValue)
                } icon: {
                    if let app = pane.app, AppIcon.image(for: app) != nil {
                        AppIcon(bundleID: app, fallback: "", size: 22)
                    } else {
                        Image(systemName: pane.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(pane.color.gradient))
                    }
                }
                .tag(pane)
            }
            .navigationSplitViewColumnWidth(200)
        } detail: {
            ZStack {
                Group {
                    switch pane ?? .island {
                    case .island: IslandPane()
                    case .alerts: AlertsPane()
                    case .music: MusicPane()
                    case .agents: AgentsPane()
                    case .shelf: ShelfPane()
                    case .timer: TimerPane()
                    case .system: SystemPane()
                    }
                }
                .id(pane)
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.2), value: pane)
            .formStyle(.grouped)
        }
        .frame(minWidth: 700, minHeight: 500)
    }
}

private struct Described: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct IslandPane: View {
    @AppStorage("expandOnHover") private var hover = false
    @AppStorage("hideFromCapture") private var hidden = false
    @AppStorage("compactSide") private var side = 72.0

    var body: some View {
        Form {
            Section("Раскрытие") {
                Toggle(isOn: $hover) { Described(title: "Раскрывать при наведении", detail: "Обычно остров раскрывается нажатием, как на iPhone") }
                LabeledContent("Закрыть") { Text("Нажатие мимо острова или Esc").foregroundStyle(.secondary) }
            }
            Section("Размер") {
                VStack(alignment: .leading) {
                    Described(title: "Ширина свёрнутого острова", detail: "Сколько места остров занимает по бокам от выреза: \(Int(side)) pt")
                    Slider(value: $side, in: 56...96, step: 4) { EmptyView() } minimumValueLabel: { Text("Уже") } maximumValueLabel: { Text("Шире") }
                }
            }
            Section("Конфиденциальность") {
                Toggle(isOn: $hidden) { Described(title: "Скрывать из скриншотов и записи экрана", detail: "Остров не попадёт в снимки, записи и демонстрацию экрана") }
            }
        }
        .navigationTitle("Остров")
    }
}

private struct AlertsPane: View {
    private static let items: [(key: String, title: String, detail: String)] = [
        ("alert.audio", "Наушники и звук", "AirPods с зарядом и смена устройства вывода"),
        ("alert.battery", "Низкий заряд", "При 20% и 10%, когда Mac не на зарядке"),
        ("alert.charging", "Зарядка", "Когда подключаете кабель"),
        ("alert.levels", "Громкость и яркость", "Полоска уровня в вырезе"),
        ("alert.downloads", "Загрузки", "Готовый файл в «Загрузках», вступит в силу после перезапуска Isle"),
        ("alert.calendar", "События календаря", "За 5 минут до начала"),
        ("alert.agentDone", "Агент закончил", "Коротко, когда ИИ-агент завершил ответ"),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(Self.items, id: \.key) { item in AlertToggle(key: item.key, title: item.title, detail: item.detail) }
            } footer: {
                Text("Оповещение раскрывает остров на несколько секунд и сворачивается само. Нажатие на него открывает то, о чём оно.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Оповещения")
    }
}

private struct AlertToggle: View {
    let key: String
    let title: String
    let detail: String
    @AppStorage private var on: Bool

    init(key: String, title: String, detail: String) {
        self.key = key
        self.title = title
        self.detail = detail
        _on = AppStorage(wrappedValue: true, key)
    }

    var body: some View {
        Toggle(isOn: $on) { Described(title: title, detail: detail) }
    }
}

private struct MusicPane: View {
    @AppStorage("music.show") private var show = true
    @AppStorage("music.tint") private var tint = true
    @AppStorage("music.hideBrowsers") private var hideBrowsers = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $show) { Described(title: "Показывать трек на свёрнутом острове", detail: "Обложка слева и эквалайзер справа от выреза") }
                Toggle(isOn: $tint) { Described(title: "Цвет из обложки", detail: "Эквалайзер и полоска трека окрашиваются в цвет обложки") }
                Toggle(isOn: $hideBrowsers) { Described(title: "Не показывать звук из браузеров", detail: "Видео в Safari, Chrome, Arc и других не попадут на остров") }
            } footer: {
                Text("Трек берётся из системного «Сейчас играет»: Музыка, Spotify, Яндекс Музыка, браузеры.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Музыка")
    }
}

private struct AgentsPane: View {
    @State private var status: [String: Bool] = [:]
    @State private var error: String?
    @State private var copied = false
    @AppStorage("agents.quietInFront") private var quiet = true
    @AppStorage("agents.sounds") private var sounds = false
    @AppStorage("agents.limits") private var limits = true

    var body: some View {
        Form {
            Section {
                ForEach(AgentIntegration.all) { integration in
                    AgentRow(integration: integration, connected: status[integration.id] ?? false) {
                        run(integration)
                    }
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                    if error.contains("hermes") || error.contains("Hermes") || error.contains("config.yaml") {
                        Button(copied ? "Скопировано" : "Скопировать настройку для Hermes") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(HermesHooks.snippet, forType: .string)
                            copied = true
                        }
                    }
                }
            } header: {
                Text("Подключение")
            } footer: {
                Text("Агенты, которые отвечают на запросы, показывают «Разрешить» и «Запретить» прямо на острове. Остальные показывают сессии, текущий инструмент и «готово». Перед изменением настроек агента Isle делает их копию. Если Isle не запущен, агенты работают как обычно.")
                    .foregroundStyle(.secondary)
            }
            Section("Поведение") {
                Toggle(isOn: $quiet) { Described(title: "Не показывать, пока открыт сам агент", detail: "Запрос из bb, Orca или Терминала появится на острове, когда вы переключитесь из этого приложения") }
                Toggle(isOn: $sounds) { Described(title: "Звук, когда агент ждёт ответа", detail: "Короткий системный сигнал при новом запросе") }
                Toggle(isOn: $limits) { Described(title: "Лимиты Claude", detail: "Читает вход Claude Code из Связки ключей и спрашивает расход у api.anthropic.com раз в 5 минут") }
            }
        }
        .navigationTitle("ИИ-агенты")
        .task { refresh() }
    }

    private func refresh() {
        status = Dictionary(uniqueKeysWithValues: AgentIntegration.all.map { ($0.id, $0.connected) })
    }

    private func run(_ integration: AgentIntegration) {
        do {
            if status[integration.id] == true { try integration.disconnect() } else { try integration.connect() }
            error = nil
        } catch {
            self.error = "\(integration.agent.title): \(error.localizedDescription)"
        }
        refresh()
    }
}

private struct AgentRow: View {
    let integration: AgentIntegration
    let connected: Bool
    let action: () -> Void

    var body: some View {
        let installed = integration.installed
        HStack(spacing: 12) {
            AgentGlyph(agent: integration.agent, size: 28)
                .opacity(installed ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(integration.agent.title)
                    Text(integration.answersOnIsland ? "ответы на острове" : "только статус")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
                }
                Text(connected ? "Подключено" : (installed ? integration.note : "Не найден на этом Mac"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(connected ? "Отключить" : "Подключить", action: action)
                .disabled(!installed && !connected)
        }
    }
}

private struct ShelfPane: View {
    @AppStorage("shelf.keepDays") private var keepDays = 0
    @AppStorage("clipboard.enabled") private var clipboard = true
    @AppStorage("clipboard.limit") private var limit = 30

    var body: some View {
        Form {
            Section("Полка") {
                Picker(selection: $keepDays) {
                    Text("Всегда").tag(0)
                    Text("1 день").tag(1)
                    Text("7 дней").tag(7)
                    Text("30 дней").tag(30)
                } label: {
                    Described(title: "Хранить файлы", detail: "Старые файлы уходят в Корзину при запуске Isle")
                }
                LabeledContent("Папка") {
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([Shelf.directory]) }
                }
            }
            Section("Буфер обмена") {
                Toggle(isOn: $clipboard) { Described(title: "Запоминать историю", detail: "Только в памяти, пароли из менеджеров паролей не сохраняются") }
                Picker("Сколько хранить", selection: $limit) {
                    Text("10").tag(10)
                    Text("30").tag(30)
                    Text("50").tag(50)
                }
                .disabled(!clipboard)
            }
        }
        .navigationTitle("Полка и буфер")
    }
}

private struct TimerPane: View {
    @AppStorage("timer.sound") private var sound = "Glass"
    private let sounds = ["Glass", "Hero", "Ping", "Submarine", "Funk", "Purr"]

    var body: some View {
        Form {
            Section {
                Picker(selection: $sound) {
                    ForEach(sounds, id: \.self) { Text($0).tag($0) }
                } label: {
                    Described(title: "Звук окончания", detail: "Системные звуки macOS")
                }
                .onChange(of: sound) { _, value in NSSound(named: value)?.play() }
                Button("Прослушать") { NSSound(named: sound)?.play() }
            }
        }
        .navigationTitle("Таймер")
    }
}

private struct SystemPane: View {
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var error: String?
    @State private var update: String?
    @State private var releaseURL: URL?

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        Form {
            Section {
                Toggle("Открывать при входе", isOn: $login)
                    .onChange(of: login) { _, value in
                        do {
                            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            error = nil
                        } catch {
                            self.error = "Не получилось: \(error.localizedDescription)"
                            login = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let error { Text(error).foregroundStyle(.red) }
            }
            Section("Обновления") {
                HStack {
                    Described(title: update ?? "Isle \(version)", detail: "Проверка идёт только по кнопке: один запрос к api.github.com")
                    Spacer()
                    if let releaseURL {
                        Button("Открыть релиз") { NSWorkspace.shared.open(releaseURL) }
                    }
                    Button("Проверить") { Task { await check() } }
                }
            }
            Section("О программе") {
                LabeledContent("Версия", value: "\(version) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                LabeledContent("Компоненты", value: "media-control, BSD-3-Clause")
                Button("Выйти из Isle") { NSApp.terminate(nil) }
            }
        }
        .navigationTitle("Система")
    }

    private func check() async {
        update = "Проверяю…"
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/ItsDarkEzz/humbar/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            update = "Не удалось проверить, нет связи с GitHub"
            return
        }
        let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
        if latest.compare(version, options: .numeric) == .orderedDescending {
            update = "Доступна версия \(latest)"
            releaseURL = (json["html_url"] as? String).flatMap(URL.init(string:))
        } else {
            update = "У вас последняя версия \(version)"
            releaseURL = nil
        }
    }
}
