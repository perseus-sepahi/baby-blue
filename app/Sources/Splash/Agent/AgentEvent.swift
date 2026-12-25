// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation

/// A tool call of the agent's, as the transcript shows it: what it is, what it was given, and how
/// it went.
struct ToolCall: Codable, Equatable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable { case running, done, failed }

    let id: String
    var name: String
    /// Its input, as compact JSON.
    var input: String = ""
    /// What it gave back, cut to `ToolCall.outputLimit`, or why it failed.
    var output: String = ""
    var status: Status = .running
    /// Where the reply's text had come to as it was made, in UTF-16 units, so that the transcript
    /// shows it between what was said before it and after; nil in a chat an earlier app kept,
    /// whose calls show over its text.
    var at: Int?

    static let outputLimit = 4000

    static func clipped(_ text: String) -> String {
        text.count > outputLimit ? String(text.prefix(outputLimit)) + "\n…" : text
    }
}

/// The agent asking before a tool acts: what it wants to do, on what, and, for an edit, the change.
struct PermissionRequest: Equatable, Sendable, Identifiable {
    let id: String
    let session: String
    /// The kind of action, as OpenCode names it: edit, shell, webfetch, websearch, read, …
    let action: String
    /// What it acts on: files, a command, an address.
    let resources: [String]
    /// The change an edit would make, as a unified diff, where it has one.
    let patch: String?
    /// Why the app asks instead of answering itself (`AutoReview`); nil where it answers nothing.
    var why: String?
    /// The tool call that asks, by its ID.
    var tool: String?
    /// The command it is about, where the request itself names only the folder outside the
    /// project's that the command works in: the answer is then the command's too.
    var command: String?
    /// The folders outside the project's a question about a change there is about
    /// (`AutoReview.Judgement`): "always" allows changes in them for the rest of the chat.
    var folders: [String] = []
}

/// The one change a tool call or a permission brings to a reply.
enum AgentUpdate: Equatable, Sendable {
    case tool(ToolCall)
    /// The question now asked; nil once it is answered.
    case permission(PermissionRequest?)
    /// The user's message OpenCode took for the turn, by which it is undone.
    case turn(String)
    /// What the model's server is doing for the turn, as its status says once a second.
    case work(AgentWork)
    /// The agent read a message sent as it worked (`AgentService.steer`), by the message's ID: what
    /// it does from here is its answer to that too. With OpenCode's own message for it, by which
    /// the turn from there on is undone, where it has one.
    case read(UUID, turn: String?)
}

/// What the model's server does for an agent's turn, from its `/status`, so that a turn that
/// shows nothing new for a while still shows it works: the request it is on, and the tokens the
/// model has written in the turn so far, its thinking and tool calls among them.
struct AgentWork: Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        /// No request of the turn's runs: a tool runs, or the next step is on its way.
        case idle
        /// Its request waits, and why: queued, or for memory.
        case waiting(String)
        /// It reads its prompt, so many tokens of so many.
        case reading(Int, of: Int)
        /// It writes.
        case writing
    }

    var stage: Stage
    /// The tokens the model has written since the turn began.
    var tokens: Int
    /// How fast it writes now, in tokens a second, while it writes.
    var speed: Double?

    /// The server's count of the tokens it has written since it started, from `/status`.
    nonisolated static func written(in status: Data) -> Int? {
        (try? JSONDecoder().decode(Status.self, from: status))?.metrics?.decode_output_tokens
    }

    /// The work `status` reports, its tokens counted from `base`, the server's count as the turn
    /// began, and its speed from `last`, the work as reported `elapsed` seconds before. The
    /// request is the turn's that is not in the background, as a title's is.
    nonisolated static func reported(_ status: Data, base: Int, last: AgentWork?, elapsed: Double) -> AgentWork? {
        guard let status = try? JSONDecoder().decode(Status.self, from: status) else { return nil }
        let tokens = max((status.metrics?.decode_output_tokens ?? base) - base, 0)
        let request = status.active_requests?.first { $0.priority != "background" }
        let stage: Stage = switch request?.phase {
        case nil: .idle
        case "queued"?: .waiting("Queued")
        case "waiting_resources"?: .waiting("Waiting for memory")
        case "waiting_prefix"?: .waiting("Queued")
        case "prefill"?: .reading(request?.prompt_processed ?? 0, of: request?.prompt_tokens ?? 0)
        default: .writing
        }
        var speed: Double?
        if stage == .writing, let last, last.stage == .writing, elapsed > 0.2, tokens > last.tokens {
            speed = Double(tokens - last.tokens) / elapsed
        } else if stage == .writing {
            speed = last?.speed
        }
        return AgentWork(stage: stage, tokens: tokens, speed: speed)
    }

    private struct Status: Decodable {
        struct Metrics: Decodable { let decode_output_tokens: Int? }
        struct Request: Decodable {
            let phase: String?
            let priority: String?
            let prompt_tokens: Int?
            let prompt_processed: Int?
        }
        let metrics: Metrics?
        let active_requests: [Request]?
    }
}

/// What OpenCode's event stream (`/api/event`) tells of a session, as the app reads it.
enum AgentEvent: Equatable, Sendable {
    /// The stream is open; what happens from now on comes through it.
    case connected
    case reasoning(session: String, delta: String)
    case text(session: String, delta: String)
    /// A stretch of thinking or of text begins: a step's own, apart from the step's before.
    case reasoningStarted(session: String)
    case textStarted(session: String)
    /// A tool call began; its input comes with `toolCalled`.
    case toolStarted(session: String, id: String, name: String)
    case toolCalled(session: String, id: String, input: String)
    case toolSucceeded(session: String, id: String, output: String)
    case toolFailed(session: String, id: String, error: String)
    case permissionAsked(PermissionRequest)
    case permissionReplied(session: String, request: String, reply: String = "")
    /// A message sent as the agent worked reached it, by OpenCode's ID of it.
    case delivered(session: String, message: String)
    /// The agent starts work: a turn, or on a message that came as the turn before ended.
    case started(session: String)
    /// A form for the user to fill in, which the app doesn't show.
    case formCreated(session: String, form: String)
    /// The tokens a step's thinking took, and all it wrote.
    case stepEnded(session: String, reasoningTokens: Int?, outputTokens: Int? = nil)
    /// The turn ended: answered, `stopped`, as by a question answered no, or failed with `error`.
    case finished(session: String, error: String?, stopped: Bool = false)

    /// The session it is about; nil for one about none.
    var session: String? {
        switch self {
        case .connected: nil
        case .reasoning(let session, _), .text(let session, _), .toolStarted(let session, _, _),
             .toolCalled(let session, _, _), .toolSucceeded(let session, _, _), .toolFailed(let session, _, _),
             .permissionReplied(let session, _, _), .formCreated(let session, _), .stepEnded(let session, _, _), .finished(let session, _, _),
             .reasoningStarted(let session), .textStarted(let session), .delivered(let session, _), .started(let session):
            session
        case .permissionAsked(let request): request.session
        }
    }

    /// The event one `data:` payload of the stream holds; nil for one the app has no use for.
    static func parse(_ payload: Data) -> AgentEvent? {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        let data = object["data"] as? [String: Any] ?? [:]
        if type == "server.connected" { return .connected }
        if type == "form.created", let form = data["form"] as? [String: Any], let session = form["sessionID"] as? String,
           let id = form["id"] as? String { return .formCreated(session: session, form: id) }
        guard let session = data["sessionID"] as? String else { return nil }
        let id = data["id"] as? String ?? ""
        switch type {
        case "session.reasoning.delta":
            return .reasoning(session: session, delta: data["delta"] as? String ?? "")
        case "session.text.delta":
            return .text(session: session, delta: data["delta"] as? String ?? "")
        case "session.reasoning.started": return .reasoningStarted(session: session)
        case "session.text.started": return .textStarted(session: session)
        case "session.inbox.delivered":
            return .delivered(session: session, message: data["inboxID"] as? String ?? "")
        case "session.execution.started": return .started(session: session)
        case "session.tool.input.started":
            return .toolStarted(session: session, id: id, name: data["name"] as? String ?? "tool")
        case "session.tool.called":
            return .toolCalled(session: session, id: id, input: compact(data["input"]))
        case "session.tool.success":
            return .toolSucceeded(session: session, id: id, output: text(of: data["content"]))
        case "session.tool.failed":
            return .toolFailed(session: session, id: id, error: message(of: data["error"]) ?? "The tool failed.")
        case "permission.asked":
            let files = (data["metadata"] as? [String: Any])?["files"] as? [[String: Any]] ?? []
            let patch = files.compactMap { $0["patch"] as? String }.joined(separator: "\n")
            return .permissionAsked(PermissionRequest(id: id, session: session, action: data["action"] as? String ?? "",
                                                      resources: data["resources"] as? [String] ?? [],
                                                      patch: patch.isEmpty ? nil : patch,
                                                      tool: (data["source"] as? [String: Any])?["id"] as? String))
        case "permission.replied":
            return .permissionReplied(session: session, request: data["requestID"] as? String ?? "", reply: data["reply"] as? String ?? "")
        case "session.step.ended":
            let tokens = data["tokens"] as? [String: Any]
            return .stepEnded(session: session, reasoningTokens: tokens?["reasoning"] as? Int,
                              // Output holds the thinking's tokens already (26 = 20 + a tool call's 6, as recorded).
                              outputTokens: tokens?["output"] as? Int)
        case "session.execution.succeeded":
            return .finished(session: session, error: nil)
        case "session.execution.interrupted":
            return .finished(session: session, error: nil, stopped: true)
        case "session.execution.failed":
            return .finished(session: session, error: message(of: data["error"]) ?? "The agent ran into a problem.")
        default:
            return nil
        }
    }

    private static func compact(_ value: Any?) -> String {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return value.map { "\($0)" } ?? "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// The text of a tool's content parts.
    private static func text(of content: Any?) -> String {
        let parts = content as? [[String: Any]] ?? []
        return ToolCall.clipped(parts.compactMap { $0["text"] as? String }.joined(separator: "\n"))
    }

    private static func message(of error: Any?) -> String? {
        if let error = error as? String { return error }
        if let error = error as? [String: Any] { return error["message"] as? String ?? (error["data"] as? [String: Any])?["message"] as? String }
        return nil
    }
}

/// Reads a server-sent event stream: the `data:` lines of each event, joined, once a blank line
/// ends it.
struct EventStreamReader {
    private var data: [String] = []

    /// The payload `line` completes, if it ends an event.
    mutating func take(_ line: String) -> Data? {
        if line.hasPrefix("data:") {
            data.append(String(line.dropFirst(5).drop { $0 == " " }))
            return nil
        }
        guard line.isEmpty, !data.isEmpty else { return nil }
        defer { data = [] }
        return Data(data.joined(separator: "\n").utf8)
    }
}

extension TranscriptMessage.Permission {
    /// The question as the transcript's card asks it.
    init(_ request: PermissionRequest) {
        id = request.id
        let what = request.resources.joined(separator: ", ")
        let question = switch request.action {
        case "webfetch": "Read a web page?"
        case "websearch": "Search the web?"
        case "edit", "write": "Change files?"
        case "shell": "Run a command?"
        case "read": "Read a file?"
        case "external_directory": request.command == nil ? "Work outside the project’s folder?" : "Run a command outside the project’s folder?"
        default: "Use \(request.action)?"
        }
        title = [question, request.why].compactMap { $0 }.joined(separator: " ")
        // A command as its line, which says more than the commands in it, each on its own.
        detail = request.command ?? what
        patch = request.patch
        if request.folders.isEmpty {
            always = "Always Allow"
            note = nil
        } else {
            // A change outside the project's folder: "always" is to the folder, for this chat.
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let named = request.folders.map { $0 == home || $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0 }
            always = "Always Allow Here"
            note = "Always Allow Here lets this chat change files in \(named.joined(separator: " and ")) without asking again."
        }
    }
}
