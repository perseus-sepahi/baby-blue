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
    /// Where OpenCode is kept as the program the app runs, for a later launch to stop should this
    /// one end without stopping it; nil where nothing keeps it, as in a test.
    @ObservationIgnored var record: ChildRecord?
    /// The process of each OpenCode started, by its port, until it ends.
    @ObservationIgnored private var launched: [Int: pid_t] = [:]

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
    /// The folders outside its project's that the user let each conversation's agent change files
    /// in, in Accept Edits and Auto: kept in `folders.json`, until the conversation is deleted.
    @ObservationIgnored private var trusted: [UUID: [String]]
    /// The agent each session runs as, the effort it asks for, and the rules set on it, as far as
    /// this launch knows.
    @ObservationIgnored private var agents: [String: String] = [:]
    @ObservationIgnored private var efforts: [String: String] = [:]
    @ObservationIgnored private var appliedRules: [String: [AgentClient.Rule]] = [:]
    /// The sessions whose commands run with the user's environment, not OpenCode's own.
    @ObservationIgnored private var cleaned: Set<String> = []
    /// The messages sent to each session as its turn runs, which its agent has yet to read.
    @ObservationIgnored private var steering: [String: Steering] = [:]
    /// What a session's last turn left to take back as it was stopped, which its next waits for.
    @ObservationIgnored private var tidying: [String: Task<Void, Never>] = [:]
    /// How many turns run now.
    @ObservationIgnored private var working = 0

    /// The messages sent to a session as its turn runs.
    private struct Steering {
        /// Those on their way to OpenCode.
        var sending: [Task<Void, Never>] = []
        /// Those it has yet to read, by OpenCode's ID of each.
        var unread: [String: UUID] = [:]
        /// A question answered no with a message, by the tool call that asked: once the call fails,
        /// the agent has the message.
        var declined: [String: UUID] = [:]
    }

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
        trusted = (try? Data(contentsOf: folder.appending(path: "Agent/folders.json")))
            .flatMap { try? JSONDecoder().decode([UUID: [String]].self, from: $0) } ?? [:]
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
        // While a turn runs, OpenCode stays as it is: started again, the turn would end with it.
        // What changed takes effect as it next starts.
        if let client, phase == .ready, working > 0 { return client }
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
        launched[port] = child.pid
        record?.keep(child)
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
        if let pid = launched.removeValue(forKey: port) { record?.forget(pid) }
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
    /// told of the messages before. Stopping the stream stops the turn. In Accept Edits and Auto,
    /// what `AutoReview` finds safe goes ahead without a question, by the mode `current` says the
    /// chat is in as each is asked: a mode changed as the turn runs takes effect at once. The turn
    /// ends once the agent has read every message sent as it ran (`steer`).
    func reply(to conversation: UUID, history: [ChatMessage], with target: ChatTarget, files: URL,
               again: Bool, place: AgentPlace? = nil, mode: ChatMode = .chat,
               current: (@MainActor () -> ChatMode)? = nil) async throws -> AsyncThrowingStream<ChatClient.Delta, Error> {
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
            // What its last turn left behind as it was stopped is gone before this one starts.
            await tidying.removeValue(forKey: kept)?.value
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
            // The app's own folders are made as they are needed; a folder of the user's that is
            // gone is said to be, not made again empty for the agent to work in.
            if place?.own != false { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path(percentEncoded: false), isDirectory: &isFolder), isFolder.boolValue else {
                throw Failure(errorDescription: "This project’s folder is missing: \((directory.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath). Choose its folder again in the project’s settings.")
            }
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
        // The commands it runs get the user's environment: OpenCode's own holds its password, and
        // the keys of the web search and the connectors.
        if !cleaned.contains(session), let running {
            try? await client.setEnvironment(session, running.commandEnvironment(base: base))
            cleaned.insert(session)
        }
        if text.isEmpty { text = "Read the attached document." }
        let events = client.events()
        let directory = place?.directory ?? workspace
        var reviews: [AutoReview.Level: AutoReview] = [:]
        steering[session] = Steering()
        working += 1
        return AsyncThrowingStream { continuation in
            let task = Task {
                defer { self.working -= 1 }
                /// Takes back what the agent never read, as the turn ends without it.
                @MainActor func withdraw() async {
                    await self.sent(to: session)
                    for message in (self.steering[session]?.unread ?? [:]).keys { try? await client.withdraw(session, message: message) }
                    self.steering[session] = nil
                }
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
                    // A command that works outside the project's folder is asked about twice, its
                    // folder and then itself: the first question is about the command, and its
                    // answer the second's too. A change there is the user's to allow by its folder.
                    var covering: [String: String] = [:]
                    var said: [String: AgentClient.Decision] = [:]
                    var outside: [String: [String]] = [:]
                    // Each stretch of text and of thinking is a paragraph of its own: a step's, apart
                    // from what the step before said.
                    var wrote = false, thought = false, breaks = false, pauses = false
                    // The turn ended with messages unread: OpenCode starts again on them by itself,
                    // and the turn goes on. Should it not, they are taken back and the turn ends.
                    var waiting: Task<Void, Never>?
                    defer { waiting?.cancel() }
                    while let event = try await iterator.next() {
                        guard event.session == session else { continue }
                        // A message on its way to OpenCode is known by its ID before what follows says it was read.
                        await self.sent(to: session)
                        switch event {
                        case .reasoningStarted: pauses = thought
                        case .textStarted: breaks = wrote
                        case .reasoning(_, let delta):
                            guard !delta.isEmpty else { break }
                            continuation.yield(.init(reasoning: (pauses ? "\n\n" : "") + delta))
                            (thought, pauses) = (true, false)
                        case .text(_, let delta):
                            guard !delta.isEmpty else { break }
                            continuation.yield(.init(text: (breaks ? "\n\n" : "") + delta))
                            (wrote, breaks) = (true, false)
                        case .toolStarted(_, let id, let name):
                            tools[id] = ToolCall(id: id, name: name)
                            // What is said after a tool call is said apart from what was said before.
                            (breaks, pauses) = (wrote, thought)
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
                            // Refused with a message, the call fails with it: the agent has read it.
                            if let message = self.steering[session]?.declined.removeValue(forKey: id) {
                                continuation.yield(.init(update: .read(message, turn: nil)))
                                (wrote, thought, breaks, pauses, reasoningTokens) = (false, false, false, false, 0)
                            }
                        case .permissionAsked(var request):
                            let call = request.tool.flatMap { tools[$0] }
                            if let tool = request.tool, let decision = said[tool], (try? await client.reply(to: request, decision)) != nil { continue }
                            if let level = (current?() ?? mode).review {
                                let review = reviews[level] ?? AutoReview(folder: directory, level: level)
                                reviews[level] = review
                                let allowed = (self.trusted[conversation] ?? []) + (request.tool.flatMap { outside[$0] } ?? [])
                                let judged = review.judge(request, tool: call?.name, input: call?.input, allowed: allowed)
                                switch judged.verdict {
                                case .allow:
                                    if (try? await client.reply(to: request, .once)) != nil { continue }
                                case .ask(let why):
                                    request.why = why
                                    request.folders = judged.folders
                                }
                            }
                            if request.action == "external_directory", let call, let tool = request.tool {
                                covering[request.id] = tool
                                if call.name == "shell" { request.command = Self.command(of: call) }
                            }
                            asked.append(request)
                            if asked.count == 1 { continuation.yield(.init(update: .permission(request))) }
                        case .permissionReplied(_, let id, let reply):
                            // Yes to a folder outside: for a command, yes to the command; for a change, the folder is its to change.
                            if let tool = covering.removeValue(forKey: id), let decision = AgentClient.Decision(rawValue: reply), decision != .reject,
                               let request = asked.first(where: { $0.id == id }) {
                                if request.command != nil { said[tool] = decision }
                                outside[tool, default: []] += request.resources.map { $0.hasSuffix("/*") ? String($0.dropLast(2)) : $0 }
                            }
                            let shown = asked.first?.id
                            asked.removeAll { $0.id == id }
                            if asked.first?.id != shown { continuation.yield(.init(update: .permission(asked.first))) }
                        // A connector's form, which nothing here can fill in: the turn would wait for good.
                        case .formCreated(_, let form): try? await client.cancelForm(session, form)
                        case .stepEnded(_, let tokens, _):
                            reasoningTokens += tokens ?? 0
                            continuation.yield(.init(reasoningTokens: reasoningTokens))
                        case .delivered(_, let message):
                            guard let read = self.steering[session]?.unread.removeValue(forKey: message) else { break }
                            waiting?.cancel()
                            waiting = nil
                            continuation.yield(.init(update: .read(read, turn: message)))
                            (wrote, thought, breaks, pauses, reasoningTokens) = (false, false, false, false, 0)
                        case .started:
                            waiting?.cancel()
                            waiting = nil
                        case .finished(_, let error, let stopped):
                            if let error { throw Failure(errorDescription: error) }
                            if !stopped, !(self.steering[session]?.unread ?? [:]).isEmpty {
                                waiting = Task {
                                    try? await Task.sleep(for: .seconds(10))
                                    guard !Task.isCancelled else { return }
                                    await withdraw()
                                    continuation.finish()
                                }
                                continue
                            }
                            // Stopped, as by a question answered no: what it never read is the app's to send next.
                            await withdraw()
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
                    if !(error is CancellationError) { await withdraw() }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { termination in
                task.cancel()
                guard case .cancelled = termination else { return }
                // Stopped by the user: the turn, and what the agent has yet to read.
                Task { @MainActor in
                    self.tidying[session] = Task {
                        await self.sent(to: session)
                        let unread = (self.steering[session]?.unread ?? [:]).keys
                        self.steering[session] = nil
                        try? await client.interrupt(session)
                        for message in unread { try? await client.withdraw(session, message: message) }
                    }
                }
            }
        }
    }

    /// The line a shell call runs, from its input.
    private static func command(of call: ToolCall) -> String? {
        let given = try? JSONSerialization.jsonObject(with: Data(call.input.utf8)) as? [String: Any]
        return given?["command"] as? String
    }

    /// Returns once every message sent to `session` as its turn runs has reached OpenCode.
    private func sent(to session: String) async {
        while let sending = steering[session]?.sending.first {
            await sending.value
            steering[session]?.sending.removeAll { $0 == sending }
        }
    }

    /// Whether `conversation`'s turn runs, so that a message can reach its agent as it works.
    func takesMessages(_ conversation: UUID) -> Bool {
        sessions[conversation].map { steering[$0] != nil } ?? false
    }

    /// Sends `text`, with `files`, to `conversation`'s agent as its turn runs: it reads it before
    /// its next step, which the turn's stream tells by `message` (`AgentUpdate.read`). Where it
    /// can't be sent, `failed` says why.
    func steer(_ conversation: UUID, message: UUID, text: String, files: [URL], failed: @escaping @MainActor (String) -> Void) {
        guard let session = sessions[conversation], steering[session] != nil, let client else {
            return failed("The agent isn’t working now.")
        }
        let sending = Task {
            do {
                guard let id = try await client.prompt(session, text: text, files: files) else {
                    throw Failure(errorDescription: "OpenCode didn’t take the message.")
                }
                // Its turn may have ended meanwhile: then OpenCode holds a message nothing waits for.
                if self.steering[session] != nil {
                    self.steering[session]?.unread[id] = message
                } else {
                    try? await client.withdraw(session, message: id)
                    failed("The reply ended before the message could be read.")
                }
            } catch {
                failed(error.localizedDescription)
            }
        }
        steering[session]?.sending.append(sending)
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

    /// Answers the agent's question `request`. A no with `text` tells the agent what to do
    /// instead, and its turn goes on: once the call that asked fails with it, the turn's stream
    /// says the agent read `message` (`AgentUpdate.read`).
    func answer(_ request: PermissionRequest, _ decision: AgentClient.Decision, saying text: String? = nil, message: UUID? = nil) {
        guard let client else { return }
        if let message, let tool = request.tool { steering[request.session]?.declined[tool] = message }
        var decision = decision
        // Always, of a change in a folder outside the project's: that folder is the chat's to change
        // from here on, by the app's own review. To OpenCode it is a yes to this one, since its
        // "always" would be to the command by its name, wherever it works.
        if decision == .always, !request.folders.isEmpty, let conversation = sessions.first(where: { $0.value == request.session })?.key {
            trusted[conversation, default: []] += request.folders.filter { !(trusted[conversation] ?? []).contains($0) }
            saveTrusted()
            decision = .once
        }
        Task { try? await client.reply(to: request, decision, message: text) }
    }

    /// The folders outside its project's that the user let `conversation`'s agent change files in.
    func trustedFolders(of conversation: UUID) -> [String] { trusted[conversation] ?? [] }

    private func saveTrusted() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? JSONEncoder().encode(trusted).write(to: root.appending(path: "folders.json"), options: .atomic)
    }

    /// The session of `conversation`, if it has one.
    func session(of conversation: UUID) -> String? { sessions[conversation] }

    /// The files `conversation`'s session changed, with their diffs: in a git repository alone,
    /// empty elsewhere; nil where it has no session or OpenCode doesn't run. A chat opened before
    /// the first message since the app started has OpenCode started for it, with `target`.
    /// `turns` are the user's messages OpenCode took for the chat's turns, in order, by which
    /// the changes are those of all of them; with none, or where OpenCode can't say for them all,
    /// as after the session moved to another folder, those of its last turn.
    func changes(of conversation: UUID, with target: ChatTarget? = nil, turns: [String] = []) async -> [AgentClient.FileChange]? {
        guard let session = sessions[conversation], let client = try? await running(with: target) else { return nil }
        if let first = turns.first, let last = turns.last, first != last, let all = try? await client.diff(session, from: first, to: last) { return all }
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
        if !conversations.isDisjoint(with: trusted.keys) {
            for id in conversations { trusted[id] = nil }
            saveTrusted()
        }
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
