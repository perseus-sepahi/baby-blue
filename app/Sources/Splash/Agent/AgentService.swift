// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Observation

/// OpenCode, the agent behind every chat: a private server the app starts on a port and password
/// of its own, pointed at the model Splash serves, and stops as the app quits. Each conversation
/// is an OpenCode session, kept by conversation in `sessions.json`.
@MainActor @Observable
final class AgentService {
    enum Phase: Equatable {
        case stopped, starting, ready
        case failed(String)
    }

    private(set) var phase = Phase.stopped
    /// The web search OpenCode gets, which a change starts it again with (`ensure`).
    var search: WebSearchProvider?
    var searchKey: String?
    /// The connectors turned on, read as OpenCode starts; a change starts it again (`ensure`).
    @ObservationIgnored var connectors: () -> [AgentConnector] = { [] }
    /// The folder of the installed skills, and the file of the instructions for every chat.
    @ObservationIgnored var skillsFolder: URL?
    @ObservationIgnored var instructionsFile: URL?
    /// The login shell's PATH, read once (`LoginPath`); nil until then, or where it gives none.
    @ObservationIgnored private var loginPath: String??

    /// Where OpenCode keeps everything of its own.
    let root: URL
    /// The folder chats work in.
    let workspace: URL
    private let log: URL
    /// How OpenCode starts, before `serve` and its options; nil where the app has none.
    private let command: [String]?
    private let base: [String: String]

    private var child: ChildProcess?
    /// The port OpenCode serves on, while it runs.
    private var port: Int?
    private var running: AgentConfiguration?
    private(set) var client: AgentClient?
    private var starting: Task<AgentClient, Error>?
    @ObservationIgnored private var sessions: [UUID: String]
    /// The agent each session runs as, the effort it asks for, and the rules set on it, as far as
    /// this launch knows.
    @ObservationIgnored private var agents: [String: String] = [:]
    @ObservationIgnored private var efforts: [String: String] = [:]
    @ObservationIgnored private var appliedRules: [String: [AgentClient.Rule]] = [:]

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// OpenCode as the app bundles it (Resources/opencode/opencode), or as `BABY_BLUE_OPENCODE` names it
    /// for development.
    static func bundledCommand(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String]? {
        let candidates = [environment["BABY_BLUE_OPENCODE"].map { URL(filePath: $0) },
                          Bundle.main.resourceURL?.appending(path: "opencode/opencode")]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }.map { [$0.path] }
    }

    /// Whether OpenCode gets the login shell's PATH: the app's does; a test's keeps its own.
    private let readsLoginPath: Bool

    init(folder: URL, log: URL, command: [String]? = AgentService.bundledCommand(),
         base: [String: String] = ProcessInfo.processInfo.environment, readsLoginPath: Bool = false) {
        self.readsLoginPath = readsLoginPath
        root = folder.appending(path: "Agent")
        workspace = folder.appending(path: "Projects/General")
        self.log = log
        self.command = command
        self.base = base
        let kept = (try? Data(contentsOf: folder.appending(path: "Agent/sessions.json")))
            .flatMap { try? JSONDecoder().decode([UUID: String].self, from: $0) }
        sessions = kept ?? [:]
    }

    /// Whether the app has OpenCode to run.
    var available: Bool { command != nil }

    // MARK: The server

    /// OpenCode, running with what `target` serves and the web search set: started, or started
    /// again where it runs with something else.
    func ensure(_ target: ChatTarget) async throws -> AgentClient {
        var configuration = AgentConfiguration(server: target.url, model: target.model, apiKey: target.apiKey,
                                               context: target.context, acceptsImages: target.acceptsImages)
        configuration.search = search
        configuration.searchKey = searchKey
        configuration.connectors = connectors()
        configuration.skillsFolder = skillsFolder?.path(percentEncoded: false)
        configuration.instructionsFile = instructionsFile?.path(percentEncoded: false)
        configuration.instructions = instructionsFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        if loginPath == nil, readsLoginPath { loginPath = .some(await LoginPath.read()) }
        configuration.path = loginPath ?? nil
        if let client, running == configuration, phase == .ready { return client }
        if let starting, running == configuration { return try await starting.value }
        stop()
        running = configuration
        let task = Task { try await start(configuration) }
        starting = task
        defer { if starting == task { starting = nil } }
        return try await task.value
    }

    private func start(_ configuration: AgentConfiguration) async throws -> AgentClient {
        guard let command else { throw Failure(errorDescription: "This copy of Baby Blue has no agent (OpenCode).") }
        phase = .starting
        let manager = FileManager.default
        let config = root.appending(path: "config/opencode")
        do {
            for folder in ["home", "data", "cache", "state"] {
                try manager.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
            }
            try manager.createDirectory(at: config, withIntermediateDirectories: true)
            try manager.createDirectory(at: workspace, withIntermediateDirectories: true)
            try configuration.json.write(to: config.appending(path: "opencode.json"), options: .atomic)
            try manager.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            phase = .failed(error.localizedDescription)
            throw error
        }
        let port = Self.freePort()
        let password = Self.password()
        let client = AgentClient(url: URL(string: "http://127.0.0.1:\(port)")!, password: password)
        let child: ChildProcess
        do {
            _ = beginLog(log, heading: "OpenCode on port \(port)")
            child = try ChildProcess(command: command + ["serve", "--hostname", "127.0.0.1", "--port", String(port)],
                                     environment: configuration.environment(root: root, password: password, base: base),
                                     log: log) { [weak self] status in
                self?.exited(status, port: port)
            }
        } catch {
            phase = .failed("OpenCode didn't start: \(error.localizedDescription)")
            throw error
        }
        self.child = child
        self.port = port
        for _ in 0..<150 {
            if await client.healthy() {
                guard self.child === child else { throw CancellationError() }
                self.client = client
                phase = .ready
                return client
            }
            guard self.child === child else { throw Failure(errorDescription: "OpenCode stopped as it started. See \(log.path).") }
            try await Task.sleep(for: .milliseconds(200))
        }
        stop()
        phase = .failed("OpenCode didn't answer within 30 seconds.")
        throw Failure(errorDescription: "OpenCode didn't answer within 30 seconds. See \(log.path).")
    }

    private func exited(_ status: Int32, port: Int) {
        guard self.port == port else { return }
        child = nil
        client = nil
        self.port = nil
        if phase != .stopped { phase = .failed("OpenCode stopped (status \(status)). See \(log.path).") }
    }

    /// Stops OpenCode, as the app quits or before it starts again.
    func stop() {
        starting?.cancel()
        starting = nil
        child?.stop(SIGTERM, killAfter: .seconds(3))
        child = nil
        client = nil
        port = nil
        running = nil
        phase = .stopped
    }

    // MARK: Chats

    /// The agent's turn on `history`'s last message, in the session of `conversation`, as the
    /// chat's deltas, with the tool calls and questions it brings (`ChatClient.Delta.update`). A
    /// conversation with no session yet, or one whose answer is asked `again`, gets a new session,
    /// told of the messages before. Stopping the stream stops the turn. In Auto, what `AutoReview`
    /// finds safe goes ahead without a question, as long as `auto` says the chat is in Auto still:
    /// a mode changed as the turn runs gets the questions at once.
    func reply(to conversation: UUID, history: [ChatMessage], with target: ChatTarget, files: URL,
               again: Bool, place: AgentPlace? = nil, mode: ChatMode = .chat,
               auto: @escaping @MainActor () -> Bool = { true }) async throws -> AsyncThrowingStream<ChatClient.Delta, Error> {
        guard let question = history.last, question.role == .user else {
            throw Failure(errorDescription: "There is no message to answer.")
        }
        let client = try await ensure(target)
        var text = question.text
        // Images go to a model that sees them; documents and PDFs always, as their files.
        var attached = (question.attachments ?? []).filter { $0.kind != .image || target.acceptsImages }
            .map { files.appending(path: $0.file) }
        // The effort chosen; none named, the model's default.
        let effort = AgentConfiguration.efforts.contains(target.effort) ? target.effort : ""
        let session: String
        if let kept = sessions[conversation], !again {
            session = kept
            // A mode changed since the last turn takes effect now, and so do its project's
            // connectors as they are now.
            if agents[kept] != mode.agent {
                try await client.setAgent(kept, mode.agent)
                agents[kept] = mode.agent
            }
            if efforts[kept] != effort {
                try await client.setModel(kept, provider: AgentConfiguration.provider, model: AgentConfiguration.modelKey,
                                          variant: effort.isEmpty ? nil : effort)
                efforts[kept] = effort
            }
            if appliedRules[kept] != Self.rules(place) {
                try await client.setRules(kept, Self.rules(place))
                appliedRules[kept] = Self.rules(place)
            }
        } else {
            let directory = place?.directory ?? workspace
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            session = try await client.createSession(directory: directory, title: ChatStore.firstLine(question.text),
                                                     agent: mode.agent, provider: AgentConfiguration.provider,
                                                     model: AgentConfiguration.modelKey,
                                                     variant: effort.isEmpty ? nil : effort, rules: Self.rules(place))
            efforts[session] = effort
            appliedRules[session] = Self.rules(place)
            sessions[conversation] = session
            agents[session] = mode.agent
            saveSessions()
            let earlier = history.dropLast()
            if !earlier.isEmpty { text = Self.preamble(earlier) + text }
            // The project's documents: whole while they fit the budget, the smallest first; listed
            // for the agent to open or search otherwise.
            let (whole, listed) = Self.budgeted(place?.documents ?? [], budget: Self.documentBudget(target.context))
            attached = whole.map(\.url) + attached
            if !listed.isEmpty { text = Self.listing(listed) + text }
            if let instructions = place?.instructions.trimmingCharacters(in: .whitespacesAndNewlines), !instructions.isEmpty {
                text = Self.instructed(instructions) + text
            }
        }
        if text.isEmpty { text = "Read the attached document." }
        let events = client.events()
        let review = mode == .auto ? AutoReview(folder: place?.directory ?? workspace) : nil
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var iterator = events.makeAsyncIterator()
                    // The stream is open before the prompt goes, so that none of the turn is missed.
                    while let event = try await iterator.next() { if event == .connected { break } }
                    // What the server is doing shows once a second while the turn runs, counted
                    // from what it had written as the turn began.
                    let base = await Self.status(of: target).flatMap(AgentWork.written(in:))
                    let watcher = base.map { base in
                        Task { await Self.watch(target, from: base) { continuation.yield(.init(update: .work($0))) } }
                    }
                    defer { watcher?.cancel() }
                    if let turn = try await client.prompt(session, text: text, files: attached) {
                        continuation.yield(.init(update: .turn(turn)))
                    }
                    var tools: [String: ToolCall] = [:]
                    var reasoningTokens = 0
                    // The questions not answered yet, which tools run at once ask together: the
                    // first shows, and the next once it is answered.
                    var asked: [PermissionRequest] = []
                    while let event = try await iterator.next() {
                        guard event.session == session else { continue }
                        switch event {
                        case .reasoning(_, let delta): continuation.yield(.init(reasoning: delta))
                        case .text(_, let delta): continuation.yield(.init(text: delta))
                        case .toolStarted(_, let id, let name):
                            tools[id] = ToolCall(id: id, name: name)
                            continuation.yield(.init(update: .tool(tools[id]!)))
                        case .toolCalled(_, let id, let input):
                            tools[id, default: ToolCall(id: id, name: "tool")].input = input
                            continuation.yield(.init(update: .tool(tools[id]!)))
                        case .toolSucceeded(_, let id, let output):
                            tools[id, default: ToolCall(id: id, name: "tool")].output = output
                            tools[id]!.status = .done
                            continuation.yield(.init(update: .tool(tools[id]!)))
                        case .toolFailed(_, let id, let error):
                            tools[id, default: ToolCall(id: id, name: "tool")].output = ToolCall.clipped(error)
                            tools[id]!.status = .failed
                            continuation.yield(.init(update: .tool(tools[id]!)))
                        case .permissionAsked(var request):
                            if let review, auto() {
                                switch review.verdict(on: request, input: request.tool.flatMap { tools[$0]?.input }) {
                                case .allow:
                                    if (try? await client.reply(to: request, .once)) != nil { continue }
                                case .ask(let why): request.why = why
                                }
                            }
                            asked.append(request)
                            if asked.count == 1 { continuation.yield(.init(update: .permission(request))) }
                        case .permissionReplied(_, let id):
                            let shown = asked.first?.id
                            asked.removeAll { $0.id == id }
                            if asked.first?.id != shown { continuation.yield(.init(update: .permission(asked.first))) }
                        // A connector's form, which nothing here can fill in: the turn would wait for good.
                        case .formCreated(_, let form): try? await client.cancelForm(session, form)
                        case .stepEnded(_, let tokens, _):
                            reasoningTokens += tokens ?? 0
                            continuation.yield(.init(reasoningTokens: reasoningTokens))
                        case .finished(_, let error):
                            if let error { throw Failure(errorDescription: error) }
                            // How fast the model wrote in the turn, as its status said while it
                            // wrote, the figure Splash's own chat shows of a reply; for a turn too
                            // short to tell, the server's own average.
                            watcher?.cancel()
                            var speed = await watcher?.value ?? nil
                            if speed == nil { speed = await Self.generationSpeed(of: target) }
                            if let speed {
                                continuation.yield(.init(tokensPerSecond: speed))
                            }
                            return continuation.finish()
                        case .connected: break
                        }
                    }
                    throw Failure(errorDescription: "OpenCode closed the connection before the reply ended.")
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { termination in
                task.cancel()
                if case .cancelled = termination { Task { try? await client.interrupt(session) } }
            }
        }
    }

    /// The decoding speed the model's server measures now, tokens a second; nil where it doesn't say.
    nonisolated static func generationSpeed(of target: ChatTarget) async -> Double? {
        await status(of: target).flatMap { Server.report($0)?.activity.generation }
    }

    /// The body of the model's server's `/status`; nil where it has none, as a server not Splash.
    nonisolated static func status(of target: ChatTarget, timeout: TimeInterval = 3) async -> Data? {
        var request = URLRequest(url: target.url.appending(path: "status"))
        request.timeoutInterval = timeout
        if let key = target.apiKey, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// Tells `report` what the model's server does, once a second, its tokens counted from `base`,
    /// until cancelled; then gives how fast the model wrote all the while it wrote, in tokens a
    /// second, nil for a turn too short to tell. The speed it reports is over the last few seconds
    /// it wrote, which a second alone, between two statuses, says unevenly.
    nonisolated static func watch(_ target: ChatTarget, from base: Int, every interval: Duration = .seconds(1),
                                  over span: Duration = .seconds(3), report: @Sendable (AgentWork) -> Void) async -> Double? {
        var writing: [(work: AgentWork, at: ContinuousClock.Instant)] = []
        var (written, time) = (0, 0.0)
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let data = await status(of: target, timeout: 2) else { continue }
            let now = ContinuousClock.now
            let previous = writing.last
            writing.removeAll { now - $0.at > span + interval / 2 }
            let first = writing.first
            let elapsed = first.map { (now - $0.at) / .seconds(1) } ?? 0
            guard let work = AgentWork.reported(data, base: base, last: first?.work, elapsed: elapsed) else { continue }
            if work.stage == .writing {
                // From one status to the next while it wrote all the way.
                if let previous {
                    written += max(work.tokens - previous.work.tokens, 0)
                    time += (now - previous.at) / .seconds(1)
                }
                writing.append((work, now))
            } else {
                writing.removeAll()
            }
            if !Task.isCancelled { report(work) }
        }
        return time >= 1.5 && written > 0 ? Double(written) / time : nil
    }

    /// Answers the agent's question `request`.
    func answer(_ request: PermissionRequest, _ decision: AgentClient.Decision) {
        guard let client else { return }
        Task { try? await client.reply(to: request, decision) }
    }

    /// The session of `conversation`, if it has one.
    func session(of conversation: UUID) -> String? { sessions[conversation] }

    /// The files `conversation`'s session changed, with their diffs: in a git repository alone,
    /// empty elsewhere; nil where it has no session or OpenCode doesn't run. A chat opened before
    /// the first message since the app started has OpenCode started for it, with `target`.
    func changes(of conversation: UUID, with target: ChatTarget? = nil) async -> [AgentClient.FileChange]? {
        guard let session = sessions[conversation], let client = try? await running(with: target) else { return nil }
        return try? await client.diff(session)
    }

    /// OpenCode as it runs, whatever it runs with, since a turn may be under way; started with
    /// `target` where it doesn't run. Nil with neither.
    private func running(with target: ChatTarget?) async throws -> AgentClient? {
        if let client { return client }
        guard let target else { return nil }
        return try await ensure(target)
    }

    /// Undoes `conversation`'s turn from the user's message `turn` on, and its changes to files.
    func undo(_ conversation: UUID, from turn: String, with target: ChatTarget? = nil) async throws {
        guard let session = sessions[conversation], let client = try await running(with: target) else {
            throw Failure(errorDescription: "This chat's agent isn't running.")
        }
        try await client.revert(session, from: turn)
    }

    /// Makes `directory` a git repository, so that its changes show and can be undone.
    func trackChanges(in directory: URL, with target: ChatTarget) async throws {
        try await ensure(target).initGit(directory)
    }

    /// Forgets the sessions of conversations deleted.
    func forget(_ conversations: Set<UUID>) {
        guard !conversations.isDisjoint(with: sessions.keys) else { return }
        for id in conversations { sessions[id] = nil }
        saveSessions()
    }

    private func saveSessions() {
        let file = root.appending(path: "sessions.json")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(sessions).write(to: file, options: .atomic)
    }

    /// A session's rules over its agent's: its project's connectors' and documents'.
    static func rules(_ place: AgentPlace?) -> [AgentClient.Rule] {
        (place?.rules ?? []) + documentRules(place)
    }

    /// The connectors OpenCode runs, by server name, with how each is; empty where it doesn't run.
    func connectorStates() async -> [String: String] {
        guard let client else { return [:] }
        return (try? await client.connectors(in: workspace)) ?? [:]
    }

    /// What lets a session read its project's documents where they are kept outside its folder, as
    /// for a project with a folder of the user's.
    static func documentRules(_ place: AgentPlace?) -> [AgentClient.Rule] {
        guard let place, let first = place.documents.first else { return [] }
        let folder = first.url.deletingLastPathComponent().path(percentEncoded: false)
        guard !folder.hasPrefix(place.directory.path(percentEncoded: false)) else { return [] }
        return ["\(folder)*", "\(folder)**"].flatMap { resource in
            ["external_directory", "read"].map { AgentClient.Rule(action: $0, resource: resource, effect: "allow") }
        }
    }

    /// The tokens of a project's documents a session's first message takes whole: 30% of the
    /// model's context, or of 32K where it doesn't say.
    static func documentBudget(_ context: Int?) -> Int {
        Int(Double(context ?? 32768) * 0.3)
    }

    /// The documents that go whole within `budget`, the smallest first, and those that don't.
    static func budgeted(_ documents: [AgentDocument], budget: Int) -> (whole: [AgentDocument], listed: [AgentDocument]) {
        var left = budget
        var whole: [AgentDocument] = [], listed: [AgentDocument] = []
        for document in documents.sorted(by: { $0.tokens < $1.tokens }) {
            if document.tokens <= left {
                whole.append(document)
                left -= document.tokens
            } else {
                listed.append(document)
            }
        }
        return (whole, listed)
    }

    /// The documents too long to go whole, as a session's first message lists them.
    static func listing(_ documents: [AgentDocument]) -> String {
        let lines = documents.map { "- \($0.name): \($0.url.path(percentEncoded: false)) (about \($0.tokens) tokens)" }
        return "This project has documents too long to include whole. Open or search them with your tools when they matter:\n"
            + lines.joined(separator: "\n") + "\n\n---\n\n"
    }

    /// A project's instructions, as a session's first message carries them.
    static func instructed(_ instructions: String) -> String {
        "Instructions for this project, from the user:\n\n\(instructions)\n\n---\n\n"
    }

    /// The messages before a session's first, told to it, as a conversation kept from before its
    /// session began, or one answered again, carries on in a new session.
    static func preamble(_ messages: some Collection<ChatMessage>) -> String {
        let lines = messages.compactMap { message -> String? in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return "\(message.role == .user ? "User" : "Assistant"): \(text)"
        }
        guard !lines.isEmpty else { return "" }
        return "Earlier in this conversation:\n\n" + lines.joined(separator: "\n\n") + "\n\n---\n\n"
    }

    // MARK: Plumbing

    static func password() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }

    /// A loopback port nothing listens on now.
    static func freePort() -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                  sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(socket, $0, length)
                _ = getsockname(socket, $0, &length)
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}
