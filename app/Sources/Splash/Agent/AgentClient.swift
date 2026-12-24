// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation

/// OpenCode's HTTP API, as the app uses it: sessions, prompts, the event stream, permission
/// replies, the messages of a session and its diff. Every request carries the server's password,
/// as HTTP Basic authentication for the user `opencode`.
struct AgentClient: Sendable {
    let url: URL
    let password: String
    var session: URLSession = .shared

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// A rule of what a session's tools may do: `effect` is allow, ask or deny, for `action` (a
    /// tool's name, or *) on `resource` (a path, a command or an address pattern, or *).
    struct Rule: Codable, Equatable, Sendable {
        let action: String
        let resource: String
        let effect: String
    }

    /// One file a session changed, as its diff gives it: git repositories only.
    struct FileChange: Decodable, Equatable, Sendable {
        let file: String
        let patch: String?
        let additions: Int?
        let deletions: Int?
        let status: String?
    }

    // MARK: Requests

    /// Creates a session working in `directory`, as `agent`, its rules `rules` over the agent's
    /// own, with `model` of `provider`, its `variant` where one is named; returns its ID.
    func createSession(directory: URL, title: String, agent: String?, provider: String, model: String,
                       variant: String? = nil, rules: [Rule]) async throws -> String {
        var body: [String: Any] = [
            "location": ["directory": directory.path(percentEncoded: false)],
            "title": title,
            "model": Self.reference(provider, model, variant),
            "permissions": rules.map { ["action": $0.action, "resource": $0.resource, "effect": $0.effect] },
        ]
        if let agent { body["agent"] = agent }
        let reply = try await send("POST", "/api/session", body)
        guard let data = reply["data"] as? [String: Any], let id = data["id"] as? String else {
            throw Failure(message: "OpenCode didn't create the session.")
        }
        return id
    }

    /// Sends `text` to `session`, with `files` as file: URLs, which starts the agent's turn, or,
    /// while a turn runs, reaches the agent before its next step; returns the ID of the user's
    /// message it made, where it says.
    @discardableResult
    func prompt(_ session: String, text: String, files: [URL] = []) async throws -> String? {
        var body: [String: Any] = ["text": text, "delivery": "steer"]
        if !files.isEmpty { body["files"] = files.map { ["uri": $0.absoluteString, "name": $0.lastPathComponent] } }
        let reply = try await send("POST", "/api/session/\(session)/prompt", body)
        return (reply["data"] as? [String: Any])?["id"] as? String
    }

    /// Takes back a message `session`'s agent has yet to read, by OpenCode's ID of it.
    func withdraw(_ session: String, message: String) async throws {
        _ = try await data(request("DELETE", "/api/session/\(session)/inbox/\(message)", nil))
    }

    /// Sets what the commands `session` runs find in their environment, and nothing else: not what
    /// OpenCode itself runs with, its password and the user's keys among it.
    func setEnvironment(_ session: String, _ variables: [String: String]) async throws {
        _ = try await data(request("PUT", "/api/session/\(session)/environment", ["variables": variables]))
    }

    /// Sets the rules of `session`, over its agent's.
    func setRules(_ session: String, _ rules: [Rule]) async throws {
        _ = try await send("PATCH", "/api/session/\(session)",
                           ["permissions": rules.map { ["action": $0.action, "resource": $0.resource, "effect": $0.effect] }])
    }

    /// The connectors (MCP servers) OpenCode knows in `directory`, by name, with how each is:
    /// connected, failed and why, or another state.
    func connectors(in directory: URL) async throws -> [String: String] {
        var request = request("GET", "", nil)
        request.url = address("/api/mcp", in: directory)
        let (data, _) = try await data(request)
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        var states: [String: String] = [:]
        for server in object?["data"] as? [[String: Any]] ?? [] {
            guard let name = server["name"] as? String else { continue }
            let status = server["status"] as? [String: Any]
            let state = status?["status"] as? String ?? "unknown"
            states[name] = (status?["error"] as? String).map { "\(state): \($0)" } ?? state
        }
        return states
    }

    /// Makes `agent` the agent `session` runs as, from its next turn.
    func setAgent(_ session: String, _ agent: String) async throws {
        _ = try await send("POST", "/api/session/\(session)/agent", ["agent": agent])
    }

    /// Makes `model` of `provider`, its `variant` where one is named, the model `session` asks, from
    /// its next turn.
    func setModel(_ session: String, provider: String, model: String, variant: String?) async throws {
        _ = try await send("POST", "/api/session/\(session)/model", ["model": Self.reference(provider, model, variant)])
    }

    private static func reference(_ provider: String, _ model: String, _ variant: String?) -> [String: String] {
        var reference = ["providerID": provider, "id": model]
        reference["variant"] = variant
        return reference
    }

    /// Takes back the form `form`, which its asker is told, and goes on without.
    func cancelForm(_ session: String, _ form: String) async throws {
        _ = try await data(request("DELETE", "/api/session/\(session)/form/\(form)", nil))
    }

    /// Undoes `session`'s turns from the user's message `message` on: their changes to files, as
    /// OpenCode's snapshots of a git repository hold them, and the messages.
    func revert(_ session: String, from message: String) async throws {
        _ = try await send("POST", "/api/session/\(session)/revert/stage", ["messageID": message, "files": true])
        _ = try await send("POST", "/api/session/\(session)/revert/commit", nil)
    }

    /// Makes `directory` a git repository, so that OpenCode can show and undo its changes.
    func initGit(_ directory: URL) async throws {
        var request = request("POST", "", nil)
        request.url = address("/api/vcs/init", in: directory)
        _ = try await data(request)
    }

    /// Stops `session`'s turn.
    func interrupt(_ session: String) async throws {
        _ = try await send("POST", "/api/session/\(session)/interrupt", nil)
    }

    enum Decision: String, Sendable { case once, always, reject }

    /// Answers `request`. A no with a `message` tells the agent what to do instead, and its turn
    /// goes on; with none, it stops.
    func reply(to request: PermissionRequest, _ decision: Decision, message: String? = nil) async throws {
        var body = ["decision": decision.rawValue]
        body["message"] = message
        _ = try await send("POST", "/api/session/\(request.session)/permission/\(request.id)/reply", body)
    }

    /// The files `session` changed, with their diffs: in its last turn, or in the turns of the
    /// user's messages `from` through `to`, by OpenCode's IDs of them.
    func diff(_ session: String, from: String? = nil, to: String? = nil) async throws -> [FileChange] {
        var components = URLComponents(url: url.appending(path: "/api/session/\(session)/diff"), resolvingAgainstBaseURL: false)!
        let range = [("from", from), ("to", to)].compactMap { name, value in value.map { URLQueryItem(name: name, value: $0) } }
        if !range.isEmpty { components.queryItems = range }
        var request = request("GET", "", nil)
        request.url = components.url
        let (data, _) = try await data(request)
        struct Reply: Decodable { let data: [FileChange] }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.data ?? []
    }

    /// The address of `path` for what OpenCode does in `directory`. A plus sign in the folder's
    /// name goes as its code: as itself, OpenCode reads it as a space.
    private func address(_ path: String, in directory: URL) -> URL? {
        var components = URLComponents(url: url.appending(path: path), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "location[directory]", value: directory.path(percentEncoded: false))]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    /// Whether the server answers, with this password.
    func healthy() async -> Bool {
        var request = request("GET", "/api/location", nil)
        request.timeoutInterval = 2
        guard let (_, response) = try? await session.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: Events

    /// OpenCode's event stream, as events the app reads (`AgentEvent`), until it is cancelled or
    /// the server closes it.
    func events() -> AsyncThrowingStream<AgentEvent, Error> {
        let request = {
            var request = self.request("GET", "/api/event", nil)
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 24 * 3600
            return request
        }()
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw Failure(message: "OpenCode's event stream refused the app.")
                    }
                    var reader = EventStreamReader()
                    var line: [UInt8] = []
                    for try await byte in bytes {
                        guard byte == UInt8(ascii: "\n") else {
                            line.append(byte)
                            continue
                        }
                        if line.last == UInt8(ascii: "\r") { line.removeLast() }
                        let text = String(decoding: line, as: UTF8.self)
                        line.removeAll(keepingCapacity: true)
                        if let payload = reader.take(text), let event = AgentEvent.parse(payload) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Plumbing

    private func request(_ method: String, _ path: String, _ body: [String: Any]?) -> URLRequest {
        var request = URLRequest(url: url.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 60
        let credentials = Data("opencode:\(password)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func data(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure(message: "OpenCode didn't answer.") }
        guard (200..<300).contains(http.statusCode) else {
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message = object?["message"] as? String ?? (object?["error"] as? [String: Any])?["message"] as? String
            throw Failure(message: message ?? "OpenCode answered \(http.statusCode).")
        }
        return (data, http)
    }

    private func send(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        let (data, _) = try await data(request(method, path, body))
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}
