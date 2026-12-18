import AppKit
import SwiftUI

@MainActor
enum Snapshots {
    static var active = false

    static func render(to directory: URL) {
        active = true
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let metrics = NotchMetrics(width: 185, height: 32)
        let music = currentMusic()
        let days = TokenLedger.shared.daily()
        let usage = Usage(fiveHour: .init(percent: 73, resetsAt: Date().addingTimeInterval(5400)), week: .init(percent: 41, resetsAt: nil), updatedAt: Date(), days: days)

        func scene(_ name: String, height: CGFloat = 96, _ configure: (IslandModel) -> Void) {
            let model = IslandModel()
            configure(model)
            let stage = ZStack(alignment: .top) {
                Color(red: 0.78, green: 0.8, blue: 0.82)
                Color(white: 0.9).frame(height: metrics.height)
                Color.black.frame(width: metrics.width, height: metrics.height)
                IslandView(model: model, metrics: metrics)
            }
            .frame(width: 760, height: height)
            let renderer = ImageRenderer(content: stage)
            renderer.scale = 2
            guard let image = renderer.cgImage else { return print("render failed: \(name)") }
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try? data?.write(to: directory.appendingPathComponent("\(name).png"))
            print("wrote \(name).png")
        }

        func session(_ id: String, _ project: String, _ phase: AgentSession.Phase) -> AgentSession {
            AgentSession(id: id, project: project, phase: phase, lastEvent: Date())
        }

        scene("01-notch") { _ in }
        scene("02-agents-limit") { model in
            model.usage = usage
            model.sessions = ["a": session("a", "isle", .working(since: Date().addingTimeInterval(-102))), "b": session("b", "landing", .working(since: Date()))]
        }
        scene("03-agents-time") { model in
            model.sessions = ["a": session("a", "isle", .working(since: Date().addingTimeInterval(-102)))]
        }
        scene("04-music") { model in model.music = music }
        scene("05-timer") { model in model.timer = RunningTimer(total: 300, endsAt: Date().addingTimeInterval(179)) }
        scene("06-volume") { model in model.flash = .volume(0.62, muted: false) }
        scene("07-brightness") { model in model.flash = .brightness(0.4) }
        scene("08-charging") { model in model.flash = .charging(82) }
        scene("08b-awake") { model in model.awake = .until(Date().addingTimeInterval(3540), hours: 1) }
        scene("09-agent-done") { model in model.flash = .agentDone(.claude, "isle") }
        scene("10-permission", height: 260) { model in
            model.sessions = ["a": session("a", "isle", .waiting)]
            model.requests = [PendingRequest(sessionID: "a", project: "isle", kind: .permission(tool: "Bash", summary: "swift build -c release && ./build.sh", canAlways: true), createdAt: Date().addingTimeInterval(-12)) { _ in }]
        }
        scene("11-question", height: 340) { model in
            model.requests = [PendingRequest(sessionID: "a", project: "isle", kind: .questions([
                Question(header: "Сборка", text: "Куда положить готовое приложение?", options: [
                    .init(label: "В «Программы»", detail: "Заменит прошлую версию Isle"),
                    .init(label: "Оставить в папке проекта", detail: "build/Isle.app"),
                ], multiSelect: false),
                Question(header: "Запуск", text: "Запускать при входе?", options: [.init(label: "Да", detail: nil), .init(label: "Нет", detail: nil)], multiSelect: false),
            ]), createdAt: Date().addingTimeInterval(-4)) { _ in }]
        }
        scene("11b-question-long", height: 560) { model in
            model.requests = [PendingRequest(sessionID: "a", project: "landing", kind: .questions([
                Question(header: "Форма", text: "Какую раскладку формы заявки оставить на телефоне, если поле телефона и выбор страны не помещаются в одну строку?", options: [
                    .init(label: "Страна над номером", detail: "Выбор страны отдельной строкой на всю ширину"),
                    .init(label: "Короткий код", detail: "Только флаг и +7 слева от номера"),
                    .init(label: "Страна в списке", detail: "Код появляется после выбора в выпадающем списке"),
                    .init(label: "Оставить как есть", detail: "Поле сжимается, подпись переносится"),
                ], multiSelect: true),
            ]), createdAt: Date().addingTimeInterval(-31)) { _ in }]
        }
        let samples = [
            sampleImage(CGSize(width: 1200, height: 900), [NSColor.systemIndigo, NSColor.systemTeal]),
            sampleImage(CGSize(width: 1640, height: 400), [NSColor.systemGreen, NSColor.systemMint]),
        ].enumerated().map { index, image -> URL in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("isle-sample-\(index).png")
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: url)
            }
            return url
        }
        func fillShelf(_ model: IslandModel) {
            model.shelf = samples
            for url in samples { model.thumbnails[url] = NSImage(contentsOf: url) }
        }
        scene("15-drop", height: 300) { model in
            model.dropTargeting = true
            fillShelf(model)
        }
        scene("16-hub-shelf", height: 600) { model in
            model.pinned = true
            model.music = music
            model.usage = usage
            fillShelf(model)
        }
        func hub(_ tab: HubTab, _ name: String, _ configure: (IslandModel) -> Void) {
            scene(name, height: 520) { model in
                model.pinned = true
                model.music = music
                model.usage = usage
                configure(model)
                model.hubTab = tab
            }
        }
        hub(.agents, "17-tab-agents") { model in
            model.sessions = [
                "claude:a": AgentSession(id: "claude:a", agent: .claude, project: "isle", phase: .working(since: Date().addingTimeInterval(-134)), lastEvent: Date(), lastTool: "Bash", host: "dev.bb.desktop"),
                "claude:b": AgentSession(id: "claude:b", agent: .claude, project: "landing", phase: .waiting, lastEvent: Date().addingTimeInterval(-5), host: "dev.bb.desktop"),
                "opencode:c": AgentSession(id: "opencode:c", agent: .opencode, project: "shop-site", phase: .working(since: Date().addingTimeInterval(-61)), lastEvent: Date().addingTimeInterval(-20), lastTool: "edit", host: "com.apple.Terminal"),
            ]
        }
        hub(.calendar, "18-tab-calendar") { model in
            let today = Calendar.current.startOfDay(for: Date())
            model.calendar = CalendarSnapshot(access: .granted, events: [
                .init(id: "1", title: "Созвон с заказчиком", start: today.addingTimeInterval(15 * 3600), end: today.addingTimeInterval(15.75 * 3600), allDay: false, color: CGColor(red: 0.04, green: 0.52, blue: 1, alpha: 1)),
                .init(id: "2", title: "Сдать макет", start: today.addingTimeInterval(18.5 * 3600), end: today.addingTimeInterval(19 * 3600), allDay: false, color: CGColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1)),
                .init(id: "3", title: "Планёрка команды", start: today.addingTimeInterval(34 * 3600), end: today.addingTimeInterval(35 * 3600), allDay: false, color: CGColor(red: 1, green: 0.62, blue: 0.04, alpha: 1)),
            ], reminders: [
                .init(id: "r1", title: "Оплатить домен", due: today),
                .init(id: "r2", title: "Ответить по прототипу", due: nil),
            ])
        }
        hub(.clipboard, "19-tab-clipboard") { model in
            model.clips = [
                ClipItem(content: .text("swift build -c release && ./build.sh"), date: Date(), sourceBundleID: nil),
                ClipItem(content: .text("https://github.com/ItsDarkEzz/humbar"), date: Date(), sourceBundleID: nil),
                ClipItem(content: .image(NSImage(contentsOf: samples[0]) ?? NSImage()), date: Date(), sourceBundleID: nil),
                ClipItem(content: .text("Isle показывает события на сегодня и завтра во вкладке «Календарь»."), date: Date(), sourceBundleID: nil),
            ]
        }
        hub(.shortcuts, "20-tab-shortcuts") { model in model.shortcutNames = ["Shazam", "CarPlay"] }
        hub(.devices, "21-tab-devices") { model in
            model.awake = .until(Date().addingTimeInterval(3 * 3600 - 60), hours: 3)
            model.battery = Battery(percent: 82, charging: true, onAC: true)
            model.devices = [DeviceBattery(name: "AirPods Pro", symbol: "airpods", parts: [("Л", 74), ("П", 71), ("Кейс", 40)])]
        }
        scene("12-hub", height: 520) { model in
            model.pinned = true
            model.music = music
            model.usage = usage
            model.sessions = ["a": session("a", "isle", .working(since: Date()))]
        }
        scene("13-hub-empty", height: 520) { model in model.pinned = true }
        scene("14-hub-timer", height: 520) { model in
            model.pinned = true
            model.music = music
            model.usage = usage
            model.timer = RunningTimer(total: 1500, endsAt: Date().addingTimeInterval(1324))
        }
    }

    private static func currentMusic() -> NowPlaying? {
        guard let binary = MediaWatcher.binary else { return nil }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["get"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return MediaWatcher.parse(payload).map { var music = $0; music.playing = true; return music }
    }
}

@MainActor
enum SelfTest {
    static func run() -> Bool {
        var failures = 0
        func check(_ condition: Bool, _ label: String) {
            print(condition ? "ok   \(label)" : "FAIL \(label)")
            if !condition { failures += 1 }
        }
        func decision(_ data: Data?) -> [String: Any]? {
            guard let data, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            return (json["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any]
        }

        let model = IslandModel()
        var reply: Data?
        let base: [String: Any] = ["session_id": "s1", "cwd": "/Users/x/isle"]
        var lastExchange: HookExchange?
        func send(_ extra: [String: Any]) {
            let exchange = HookExchange { reply = $0 }
            lastExchange = exchange
            AgentCenter.handle(base.merging(extra) { $1 }, model: model, exchange: exchange)
        }

        send(["hook_event_name": "UserPromptSubmit", "prompt": "hi"])
        check(reply?.isEmpty == true, "plain events answer with an empty body")
        check(model.presentation == .compact(.agents(working: 1, waiting: 0)), "a prompt shows the agent compact")

        reply = nil
        let suggestion: [String: Any] = ["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test"]], "behavior": "allow", "destination": "localSettings"]
        send(["hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "npm test"], "permission_suggestions": [suggestion]])
        check(reply == nil, "a permission request is held open")
        guard case .request(let id) = model.presentation else { check(false, "the request takes over the island"); return false }
        check(model.sessions["claude:s1"]?.phase == .waiting, "the session waits for an answer")
        model.resolve(id, with: .allowAlways)
        let always = decision(reply)
        check(always?["behavior"] as? String == "allow", "Always answers allow")
        check((always?["updatedPermissions"] as? [[String: Any]])?.first?["type"] as? String == "addRules", "Always echoes the suggested rule")
        check(model.requests.isEmpty, "the answered request leaves the island")

        reply = nil
        send(["hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "rm -rf build"]])
        model.resolve(model.requests[0].id, with: .deny(nil))
        check(decision(reply)?["behavior"] as? String == "deny", "Deny answers deny")

        reply = nil
        let questions: [[String: Any]] = [["question": "Which?", "header": "Pick", "options": [["label": "A", "description": "first"], ["label": "B"]], "multiSelect": false]]
        send(["hook_event_name": "PermissionRequest", "tool_name": "AskUserQuestion", "tool_input": ["questions": questions]])
        if case .questions(let parsed) = model.requests.first?.kind {
            check(parsed.first?.options.map(\.label) == ["A", "B"], "questions are parsed with their options")
        } else {
            check(false, "AskUserQuestion becomes a question card")
        }
        model.resolve(model.requests[0].id, with: .answer(["Which?": "B"]))
        let answered = decision(reply)?["updatedInput"] as? [String: Any]
        check((answered?["answers"] as? [String: String])?["Which?"] == "B", "the answer goes back inside updatedInput")
        check(answered?["questions"] != nil, "updatedInput keeps the original questions")

        send(["hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        send(["hook_event_name": "PostToolUse", "tool_name": "Read", "tool_input": ["file_path": "/tmp/a"], "agent_id": "sub1"])
        check(model.requests.count == 1, "a parallel tool finishing keeps the pending request")
        send(["hook_event_name": "PostToolUse", "tool_name": "Bash", "tool_input": ["command": "ls"]])
        check(model.requests.isEmpty, "answering in the terminal clears the island")

        send(["hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "make"]])
        lastExchange?.onClose?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check(model.requests.isEmpty, "a dropped connection removes its request")

        send(["hook_event_name": "PermissionRequest", "_agent": "opencode", "session_id": "o1", "request_id": "per_1", "tool_name": "bash", "tool_input": ["command": "git push"]])
        check(model.requests.first?.agent == .opencode, "OpenCode requests are tagged with their agent")
        check(model.activeAgents == [.claude, .opencode], "both agents show in the compact island")
        send(["hook_event_name": "PermissionResolved", "_agent": "opencode", "session_id": "o1", "request_id": "per_1"])
        check(model.requests.isEmpty, "a request answered inside OpenCode leaves the island")
        send(["hook_event_name": "SessionEnd", "_agent": "opencode", "session_id": "o1"])

        send(["hook_event_name": "Stop"])
        check(model.flash == .agentDone(.claude, "isle"), "Stop after work flashes done")
        model.flash = nil
        check(model.presentation == .notch, "an idle session leaves only the notch")
        send(["hook_event_name": "SessionEnd", "reason": "other"])
        check(model.sessions.isEmpty, "SessionEnd forgets the session")

        let request = HTTPRequest(Data("POST /hook HTTP/1.1\r\nX-Humbar-Token: t\r\nContent-Length: 2\r\n\r\n{}".utf8))
        check(request?.headers["x-humbar-token"] == "t" && request?.body == Data("{}".utf8), "HTTP parser reads headers and body")
        check(HTTPRequest(Data("POST /hook HTTP/1.1\r\nContent-Length: 10\r\n\r\n{}".utf8)) == nil, "HTTP parser waits for the full body")

        print(failures == 0 ? "all checks passed" : "\(failures) checks failed")
        return failures == 0
    }
}

@MainActor
private func sampleImage(_ size: CGSize, _ colors: [NSColor]) -> NSImage {
    NSImage(size: size, flipped: false) { rect in
        NSGradient(colors: colors)?.draw(in: rect, angle: 35)
        return true
    }
}
