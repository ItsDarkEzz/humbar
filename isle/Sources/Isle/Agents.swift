import AppKit

@MainActor
enum AgentCenter {
    static let requestLifetime: TimeInterval = 290

    static func handle(_ raw: [String: Any], model: IslandModel, exchange: HookExchange) {
        let body = AgentEvents.normalize(raw)
        let respond = exchange.respond
        let event = body["hook_event_name"] as? String ?? ""
        let agent = AgentKind(rawValue: body["_agent"] as? String ?? "") ?? .claude
        let sessionID = "\(agent.rawValue):\(body["session_id"] as? String ?? "unknown")"
        let project = (body["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Claude Code"
        let now = Date()

        var session = model.sessions[sessionID] ?? AgentSession(id: sessionID, agent: agent, project: project, phase: .idle(since: now), lastEvent: now)
        session.project = project
        session.lastEvent = now
        if let host = body["_host"] as? String, session.host != host {
            session.host = host
            Log.write("host \(sessionID) \(host)")
        }

        switch event {
        case "SessionEnd":
            dropRequests(of: sessionID, model: model)
            model.sessions[sessionID] = nil
            return respond(Data())
        case "UserPromptSubmit", "PreToolUse", "PostToolUse":
            if event == "PreToolUse" { session.lastTool = body["tool_name"] as? String }
            if event == "UserPromptSubmit" { session.lastTool = nil }
            if event == "UserPromptSubmit" { dropRequests(of: sessionID, model: model) }
            if event == "PostToolUse" {
                let key = callKey(body)
                for request in model.requests where request.sessionID == sessionID && request.callKey == key {
                    model.resolve(request.id, with: .passThrough)
                }
            }
            if model.requests.contains(where: { $0.sessionID == sessionID }) {
                session.phase = .waiting
            } else if case .working = session.phase {
            } else {
                session.phase = .working(since: now)
            }
        case "Stop":
            dropRequests(of: sessionID, model: model)
            let wasWorking: Bool = { if case .working = session.phase { return true } else { return false } }()
            session.phase = .idle(since: now)
            if wasWorking, Preferences.alert("agentDone") { model.show(.agentDone(agent, project), for: 3) }
        case "PermissionResolved":
            let requestID = body["request_id"] as? String
            for request in model.requests where request.sessionID == sessionID && request.requestID == requestID {
                model.resolve(request.id, with: .passThrough)
            }
        case "Notification":
            if body["notification_type"] as? String == "idle_prompt" { session.phase = .idle(since: now) }
        case "PermissionRequest":
            session.phase = .waiting
            model.sessions[sessionID] = session
            return enqueue(body, agent: agent, sessionID: sessionID, project: project, model: model, exchange: exchange)
        default:
            break
        }
        model.sessions[sessionID] = session
        respond(Data())
    }

    private static func enqueue(_ body: [String: Any], agent: AgentKind, sessionID: String, project: String, model: IslandModel, exchange: HookExchange) {
        let tool = body["tool_name"] as? String ?? "Tool"
        let input = body["tool_input"] as? [String: Any] ?? [:]
        let suggestions = body["permission_suggestions"] as? [[String: Any]] ?? []

        let kind: PendingRequest.Kind
        if tool == "AskUserQuestion", let questions = parseQuestions(input), !questions.isEmpty {
            kind = .questions(questions)
        } else {
            kind = .permission(tool: tool, summary: summary(tool: tool, input: input), canAlways: !suggestions.isEmpty)
        }

        var request = PendingRequest(sessionID: sessionID, project: project, kind: kind, createdAt: Date()) { reply in
            exchange.respond(encode(reply, input: input, suggestions: suggestions, agent: agent))
        }
        request.callKey = callKey(body)
        request.agent = agent
        request.requestID = body["request_id"] as? String
        request.host = body["_host"] as? String ?? model.sessions[sessionID]?.host
        model.requests.append(request)
        if Preferences.bool("agents.sounds") { NSSound(named: "Tink")?.play() }
        let id = request.id
        exchange.onClose = {
            DispatchQueue.main.async { MainActor.assumeIsolated { model.discard(id) } }
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(requestLifetime))
            model.resolve(request.id, with: .passThrough)
        }
    }

    static func callKey(_ body: [String: Any]) -> String {
        let input = (body["tool_input"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) } ?? Data()
        return "\(body["agent_id"] as? String ?? "")|\(body["tool_name"] as? String ?? "")|\(String(decoding: input, as: UTF8.self))"
    }

    private static func dropRequests(of sessionID: String, model: IslandModel) {
        for request in model.requests where request.sessionID == sessionID {
            model.resolve(request.id, with: .passThrough)
        }
    }

    static func encode(_ reply: HookReply, input: [String: Any], suggestions: [[String: Any]], agent: AgentKind = .claude) -> Data {
        var decision: [String: Any]
        switch reply {
        case .passThrough:
            return Data()
        case .allow:
            decision = ["behavior": "allow"]
        case .allowAlways:
            decision = ["behavior": "allow", "updatedPermissions": suggestions]
        case .deny(let message):
            decision = ["behavior": "deny", "message": message ?? "Отклонено на острове", "interrupt": false]
        case .answer(let answers):
            var updated = input
            updated["answers"] = answers
            decision = ["behavior": "allow", "updatedInput": updated]
        }
        if agent == .copilot { return (try? JSONSerialization.data(withJSONObject: decision)) ?? Data() }
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        return (try? JSONSerialization.data(withJSONObject: output)) ?? Data()
    }

    static func parseQuestions(_ input: [String: Any]) -> [Question]? {
        guard let raw = input["questions"] as? [[String: Any]] else { return nil }
        return raw.compactMap { item in
            guard let text = item["question"] as? String else { return nil }
            let options = (item["options"] as? [[String: Any]] ?? []).compactMap { option -> Question.Option? in
                guard let label = option["label"] as? String else { return nil }
                return Question.Option(label: label, detail: option["description"] as? String)
            }
            return Question(header: item["header"] as? String, text: text, options: options, multiSelect: item["multiSelect"] as? Bool ?? false)
        }
    }

    static func summary(tool: String, input: [String: Any]) -> String {
        let keys = ["command", "file_path", "url", "pattern", "path", "prompt", "description"]
        for key in keys {
            if let value = input[key] as? String, !value.isEmpty {
                let home = NSHomeDirectory()
                return value.replacingOccurrences(of: home, with: "~")
            }
        }
        return tool
    }
}

enum AgentEvents {
    private static let names: [AgentKind: [String: String]] = [
        .gemini: ["BeforeAgent": "UserPromptSubmit", "BeforeTool": "PreToolUse", "AfterTool": "PostToolUse", "AfterAgent": "Stop"],
        .cursor: ["sessionStart": "SessionStart", "sessionEnd": "SessionEnd", "beforeSubmitPrompt": "UserPromptSubmit",
                  "preToolUse": "PreToolUse", "postToolUse": "PostToolUse", "stop": "Stop"],
        .copilot: ["sessionStart": "SessionStart", "sessionEnd": "SessionEnd", "userPromptSubmitted": "UserPromptSubmit",
                   "preToolUse": "PreToolUse", "postToolUse": "PostToolUse", "permissionRequest": "PermissionRequest",
                   "agentStop": "Stop", "notification": "Notification"],
        .hermes: ["on_session_start": "SessionStart", "on_session_end": "SessionEnd", "on_session_finalize": "SessionEnd",
                  "pre_llm_call": "UserPromptSubmit", "pre_tool_call": "PreToolUse", "post_tool_call": "PostToolUse",
                  "agent_loop_stopped": "Stop"],
    ]

    static func normalize(_ raw: [String: Any]) -> [String: Any] {
        var body = raw
        let agent = AgentKind(rawValue: raw["_agent"] as? String ?? "") ?? .claude
        let native = raw["_event"] as? String ?? raw["hook_event_name"] as? String ?? raw["hookEventName"] as? String ?? ""
        body["hook_event_name"] = names[agent]?[native] ?? native
        let aliases: [(from: String, to: String)] = [("sessionId", "session_id"), ("conversation_id", "session_id"), ("toolName", "tool_name"), ("toolArgs", "tool_input")]
        for alias in aliases where body[alias.to] == nil {
            if let value = body[alias.from] { body[alias.to] = value }
        }
        if let text = body["tool_input"] as? String, let parsed = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            body["tool_input"] = parsed
        }
        if body["cwd"] == nil, let roots = body["workspace_roots"] as? [String], let first = roots.first { body["cwd"] = first }
        return body
    }
}
