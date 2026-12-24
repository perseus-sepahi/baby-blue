// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import Foundation
import Testing

@testable import Splash

/// The agent (OpenCode): its events as recorded from a real turn, its config and environment, and
/// a whole turn against a fake server (Fakes/opencode_server.py).
@MainActor
struct OpenCodeAgentTests {
    /// The real interpreter behind /usr/bin/python3, which can be Apple's launcher.
    static let python: String = {
        let resolver = Process()
        resolver.executableURL = URL(filePath: "/usr/bin/python3")
        resolver.arguments = ["-c", "import sys; print(sys.executable)"]
        let output = Pipe()
        resolver.standardOutput = output
        try? resolver.run()
        resolver.waitUntilExit()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    /// A service whose OpenCode is the fake, in a folder of its own.
    static func service() throws -> (AgentService, URL) {
        let script = try #require(Bundle.module.url(forResource: "opencode_server", withExtension: "py", subdirectory: "Fakes"))
        let folder = FileManager.default.temporaryDirectory.appending(path: "agent-\(UUID().uuidString)")
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [python, script.path(percentEncoded: false)], base: ["PATH": "/usr/bin:/bin"])
        return (service, folder)
    }

    static let target = ChatTarget(url: URL(string: "http://127.0.0.1:8000")!, model: "Org/Model-GGUF:Q4_K_M",
                                   acceptsImages: false, effort: "", context: 65536)

    /// The requests the fake took, in order.
    static func requests(in folder: URL) -> [[String: Any]] {
        let text = (try? String(contentsOf: folder.appending(path: "Agent/state/requests.jsonl"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    @Test func aRecordedTurnReadsAsTheAppNeedsIt() throws {
        let url = try #require(Bundle.module.url(forResource: "opencode_events", withExtension: "sse", subdirectory: "Fakes"))
        let text = try String(contentsOf: url, encoding: .utf8)
        var reader = EventStreamReader()
        var events: [AgentEvent] = []
        for line in text.components(separatedBy: "\n") {
            if let payload = reader.take(line), let event = AgentEvent.parse(payload) { events.append(event) }
        }
        #expect(events.first == .connected)
        let session = "ses_da4c5e950ffeg9JpTr1u2tC9j8"
        #expect(events.contains(.toolStarted(session: session, id: "call_a6fdc6aa280fce05443e0ef11aa5d0d8_0", name: "read")))
        #expect(events.contains(.toolCalled(session: session, id: "call_a6fdc6aa280fce05443e0ef11aa5d0d8_0", input: #"{"path":"notes.md"}"#)))
        let asked = events.compactMap { if case .permissionAsked(let request) = $0 { request } else { nil } }
        #expect(asked.count == 1)
        #expect(asked.first?.action == "edit" && asked.first?.resources == ["notes.md"])
        #expect(asked.first?.patch?.contains("+Second line.") == true)
        let text_ = events.compactMap { if case .text(_, let delta) = $0 { delta } else { nil } }.joined()
        #expect(text_ == "Added 'Second line.' to the end of notes.md.")
        #expect(events.last == .finished(session: session, error: nil))
    }

    @Test func theConfigPointsAtSplashAndSearchesOnlyWithAKey() throws {
        var configuration = AgentConfiguration(server: URL(string: "http://127.0.0.1:8123")!, model: "Org/Model",
                                               apiKey: nil, context: 32768, acceptsImages: false)
        var config = try #require(try JSONSerialization.jsonObject(with: configuration.json) as? [String: Any])
        #expect(config["websearch"] as? Bool == false)
        #expect(config["update"] as? String == "disable")
        let provider = try #require((config["providers"] as? [String: Any])?["splash"] as? [String: Any])
        let settings = try #require(provider["settings"] as? [String: Any])
        #expect(settings["baseURL"] as? String == "http://127.0.0.1:8123/v1")
        #expect(settings["apiKey"] as? String == "splash-local")
        // A key the server asks for goes in the environment too, by a name the config gives: no file holds it.
        let keyed = AgentConfiguration(server: URL(string: "http://127.0.0.1:8123")!, model: "Org/Model", apiKey: "the-key", context: nil, acceptsImages: false)
        #expect(!String(decoding: keyed.json, as: UTF8.self).contains("the-key"))
        #expect(String(decoding: keyed.json, as: UTF8.self).contains("{env:BABY_BLUE_MODEL_KEY}"))
        #expect(keyed.environment(root: URL(filePath: "/tmp/x"), password: "pw", base: [:])["BABY_BLUE_MODEL_KEY"] == "the-key")
        // What a session's commands get: the user's, and none of that.
        let commands = keyed.commandEnvironment(base: ["PATH": "/bin", "HOME": "/Users/me", "SECRET_TOKEN": "x", "XDG_CONFIG_HOME": "/x"])
        #expect(commands == ["PATH": "/bin", "HOME": "/Users/me"])
        let model = try #require((provider["models"] as? [String: Any])?["local"] as? [String: Any])
        #expect(model["modelID"] as? String == "Org/Model")
        #expect((model["limit"] as? [String: Any])?["context"] as? Int == 32768)
        configuration.search = .exa
        configuration.searchKey = "secret"
        config = try #require(try JSONSerialization.jsonObject(with: configuration.json) as? [String: Any])
        #expect((config["websearch"] as? [String: Any])?["provider"] as? String == "exa")
        // The key goes in the environment, never the config file.
        #expect(!String(decoding: configuration.json, as: UTF8.self).contains("secret"))
        let root = URL(filePath: "/tmp/babyblue-agent")
        let environment = configuration.environment(root: root, password: "pw", base: ["PATH": "/bin", "SECRET_TOKEN": "x"])
        #expect(environment["EXA_API_KEY"] == "secret")
        #expect(environment["OPENCODE_SERVER_PASSWORD"] == "pw")
        #expect(environment["XDG_CONFIG_HOME"] == "/tmp/babyblue-agent/config")
        // HOME is the user's, for code sessions' commands; OpenCode's folders are Baby Blue's.
        #expect(environment["HOME"] == nil)
        #expect(configuration.environment(root: root, password: "pw", base: ["HOME": "/Users/me"])["HOME"] == "/Users/me")
        #expect(environment["DO_NOT_TRACK"] == "1" && environment["OPENCODE_DISABLE_CLAUDE_CODE"] == "1")
        // Nothing else of the app's environment reaches OpenCode.
        #expect(environment["SECRET_TOKEN"] == nil)
    }

    @Test func aTurnAsksBeforeItReadsAPageThenAnswers() async throws {
        let (service, folder) = try Self.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let conversation = UUID()
        let history = [ChatMessage(role: .user, text: "Please ask before reading example.com")]
        let deltas = try await service.reply(to: conversation, history: history, with: Self.target, files: folder, again: false)
        var text = "", reasoning = "", tools: [ToolCall] = [], asked: PermissionRequest?
        for try await delta in deltas {
            text += delta.text
            reasoning += delta.reasoning
            switch delta.update {
            case .tool(let call)?:
                tools.removeAll { $0.id == call.id }
                tools.append(call)
            case .permission(let request)?:
                if let request {
                    asked = request
                    service.answer(request, .once)
                }
            case .turn?, .work?, .read?, nil: break
            }
        }
        #expect(text == "Here is the answer.")
        #expect(reasoning == "Thinking about it.")
        #expect(asked?.action == "webfetch" && asked?.resources == ["https://example.com"])
        #expect(tools.count == 1 && tools.first?.name == "webfetch" && tools.first?.status == .done)
        #expect(tools.first?.output == "Example Domain")
        let requests = Self.requests(in: folder)
        let created = try #require(requests.first { $0["path"] as? String == "/api/session" }?["body"] as? [String: Any])
        #expect(created["agent"] as? String == "chat")
        #expect((created["location"] as? [String: Any])?["directory"] as? String
            == service.workspace.path(percentEncoded: false))
        #expect(requests.contains { ($0["path"] as? String)?.hasSuffix("/permission/per_1/reply") == true
            && ($0["body"] as? [String: Any])?["decision"] as? String == "once" })
        #expect(service.phase == .ready)
    }

    @Test func aConversationKeepsItsSessionAndAnAnswerAskedAgainGetsANewOne() async throws {
        let (service, folder) = try Self.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let conversation = UUID()
        var history = [ChatMessage(role: .user, text: "Hello")]
        for try await _ in try await service.reply(to: conversation, history: history, with: Self.target, files: folder, again: false) {}
        history += [ChatMessage(role: .assistant, text: "Hi there."), ChatMessage(role: .user, text: "And again")]
        for try await _ in try await service.reply(to: conversation, history: history, with: Self.target, files: folder, again: false) {}
        for try await _ in try await service.reply(to: conversation, history: history, with: Self.target, files: folder, again: true) {}
        let requests = Self.requests(in: folder)
        let prompts = requests.filter { ($0["path"] as? String)?.hasSuffix("/prompt") == true }
        #expect(prompts.map { $0["path"] as? String } == ["/api/session/ses_fake1/prompt", "/api/session/ses_fake1/prompt",
                                                         "/api/session/ses_fake2/prompt"])
        // A new session is told of the messages before.
        let told = try #require((prompts.last?["body"] as? [String: Any])?["text"] as? String)
        #expect(told.hasPrefix("Earlier in this conversation:\n\nUser: Hello\n\nAssistant: Hi there."))
        #expect(told.hasSuffix("And again"))
    }

    @Test func aFailedTurnSaysWhy() async throws {
        let (service, folder) = try Self.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: "please fail")],
                                             with: Self.target, files: folder, again: false)
        await #expect(throws: AgentService.Failure.self) {
            for try await _ in deltas {}
        }
    }

    @Test func aChatGoesThroughTheAgentAndKeepsItsToolCalls() async throws {
        let (service, folder) = try Self.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let chats = ChatStore(folder: folder.appending(path: "Chats"))
        chats.agent = service
        chats.send("Please ask before reading example.com", attachments: [], to: Self.target)
        try await waitFor(chats.reply?.live.permission != nil, "the agent asks")
        chats.answer(.always)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let answer = try #require(chats.conversations.first?.messages.last)
        #expect(answer.text == "Here is the answer.")
        #expect(answer.tools?.first?.name == "webfetch" && answer.tools?.first?.status == .done)
        #expect(Self.requests(in: folder).contains { ($0["body"] as? [String: Any])?["decision"] as? String == "always" })
    }

    @Test func noAgentMeansNoAgent() {
        #expect(AgentService.bundledCommand(environment: [:]) == nil || Bundle.main.resourceURL != nil)
        let service = AgentService(folder: URL(filePath: "/tmp/none"), log: URL(filePath: "/tmp/none.log"), command: nil)
        #expect(!service.available)
    }
}

/// The agent with the real OpenCode and the model a Splash server serves: runs when
/// `BABY_BLUE_LIVE_OPENCODE` names OpenCode's binary and `BABY_BLUE_LIVE_MODEL` the model served on
/// `BABY_BLUE_LIVE_PORT` (8000 by default).
@MainActor
struct LiveAgentTests {
    nonisolated static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentReadsAPageAfterAsking() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-agent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        let port = Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000"
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(port)")!, model: Self.environment["BABY_BLUE_LIVE_MODEL"]!,
                                acceptsImages: false, effort: "", context: 65536)
        let question = "Read the page https://example.com and tell me its title, in one short sentence."
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: question)],
                                             with: target, files: folder, again: false)
        var text = "", tools: [ToolCall] = [], asked: [PermissionRequest] = []
        for try await delta in deltas {
            text += delta.text
            switch delta.update {
            case .tool(let call)?:
                tools.removeAll { $0.id == call.id }
                tools.append(call)
            case .permission(let request?)?:
                asked.append(request)
                service.answer(request, .once)
            default: break
            }
        }
        print("LIVE reply:", text)
        print("LIVE tools:", tools.map { "\($0.name) \($0.status) \($0.input)" })
        print("LIVE asked:", asked.map { "\($0.action) \($0.resources)" })
        #expect(asked.contains { $0.action == "webfetch" })
        #expect(tools.contains { $0.name == "webfetch" && $0.status == .done })
        #expect(text.contains("Example Domain"))
    }

    // The turn says what the model's server does for it once a second, the tokens counted up.
    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentSaysWhatItDoesAsItWorks() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-work-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: true, effort: "", context: 65536)
        let question = "Write a 300-word story about a lagoon at dawn."
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: question)],
                                             with: target, files: folder, again: false)
        var works: [AgentWork] = [], text = "", speed: Double?
        for try await delta in deltas {
            text += delta.text
            speed = delta.tokensPerSecond ?? speed
            if case .work(let work)? = delta.update { works.append(work) }
        }
        print("LIVE work:", works.map { "\($0.stage) \($0.tokens) \($0.speed.map { Int($0) } ?? 0)" }, "reply speed:", speed ?? 0)
        // The reply's speed, as the turn measured it, near what it said as it wrote.
        let said = works.compactMap(\.speed).suffix(3)
        #expect(abs((speed ?? 0) - said.reduce(0, +) / Double(max(said.count, 1))) < 80)
        #expect(works.contains { $0.stage == .writing && $0.tokens > 0 })
        #expect(works.contains { ($0.speed ?? 0) > 50 })
        // Counted up, never down.
        #expect(zip(works, works.dropFirst()).allSatisfy { $0.tokens <= $1.tokens })
        #expect(text.count > 500)
    }

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentSaysWhichModelItIs() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-who-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: true, effort: "", context: 65536)
        var text = ""
        for try await delta in try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: "Who are you? One sentence.")],
                                                       with: target, files: folder, again: false) {
            text += delta.text
        }
        print("LIVE who:", text)
        #expect(text.contains("Qwen"))
    }

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentUsesASkillAndTheInstructions() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-skill-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let skills = SkillStore(folder: folder.appending(path: "Skills", directoryHint: .isDirectory))
        let source = folder.appending(path: "source/haiku-writer", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try SkillTests.haiku.write(to: source.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        try skills.install(from: source)
        let instructions = folder.appending(path: "Instructions.md")
        try "End every answer with the word PELICAN on its own line.".write(to: instructions, atomically: true, encoding: .utf8)
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        service.skillsFolder = skills.folder
        service.instructionsFile = instructions
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: false, effort: "", context: 65536)
        let place = AgentPlace(directory: folder, instructions: "", rules: skills.rules(using: []))
        var text = "", tools: [String] = [], speed: Double?
        for try await delta in try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: "Write me a haiku about the sea.")],
                                                       with: target, files: folder, again: false, place: place) {
            text += delta.text
            speed = delta.tokensPerSecond ?? speed
            if case .tool(let call)? = delta.update, call.status == .done { tools.append(call.name) }
            if case .permission(let request?)? = delta.update { service.answer(request, .once) }
        }
        print("LIVE skill:", text.replacingOccurrences(of: "\n", with: " / "), tools, speed.map { "\(Int($0)) tok/s" } ?? "no speed")
        #expect(tools.contains("skill"))
        #expect(text.contains("PELICAN"))
        #expect(speed != nil)
    }

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_IMAGE"] != nil && environment["BABY_BLUE_LIVE_OPENCODE"] != nil))
    func theRealAgentSeesAnImage() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-image-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Data(contentsOf: URL(filePath: Self.environment["BABY_BLUE_LIVE_IMAGE"]!))
        let image = Attachment(kind: .image, type: "image/png", bytes: data.count)
        #expect(image.write(data, in: folder))
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: true, effort: "", context: 65536)
        let question = ChatMessage(role: .user, text: "What words are written in the attached image? Answer in one sentence.",
                                   attachments: [image])
        var text = ""
        for try await delta in try await service.reply(to: UUID(), history: [question], with: target, files: folder, again: false) {
            text += delta.text
            if case .permission(let request?)? = delta.update { service.answer(request, .once) }
        }
        print("LIVE image:", text)
        #expect(text.uppercased().contains("LAGOON 7"))
    }

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentUsesAProjectsConnectorAlone() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-mcp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = try #require(Bundle.module.url(forResource: "mcp_server", withExtension: "py", subdirectory: "Fakes"))
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        service.connectors = { [AgentConnector(server: "lab", kind: .local, command: ["/usr/bin/python3", script.path(percentEncoded: false)],
                                               url: "", secrets: ["LAB_TOKEN": "unused"])] }
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: false, effort: "", context: 65536)
        func ask(_ effect: String) async throws -> (text: String, asked: [String]) {
            let place = AgentPlace(directory: folder, instructions: "", rules: [.init(action: "lab_*", resource: "*", effect: effect)])
            let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: "Use the lab_secret tool and tell me the secret word, in one sentence. If you can't use it, say so.")],
                                                 with: target, files: folder, again: false, place: place)
            var text = "", asked: [String] = []
            for try await delta in deltas {
                text += delta.text
                if case .permission(let request?)? = delta.update {
                    asked.append(request.action)
                    service.answer(request, .once)
                }
            }
            return (text, asked)
        }
        let used = try await ask("ask")
        print("LIVE mcp used:", used.text.prefix(120), used.asked)
        #expect(used.asked == ["lab_lab_secret"])
        #expect(used.text.contains("HERON-42"))
        let unused = try await ask("deny")
        print("LIVE mcp unused:", unused.text.prefix(160), unused.asked)
        #expect(unused.asked.isEmpty)
        #expect(!unused.text.contains("HERON-42"))
        var states: [String: String] = [:]
        for _ in 0..<20 where states["lab"] != "connected" {
            states = await service.connectorStates()
            try await Task.sleep(for: .milliseconds(500))
        }
        print("LIVE mcp states:", states)
        #expect(states["lab"] == "connected")
    }

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentCodesAsksAndUndoes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-code-\(UUID().uuidString)")
        let repo = folder.appending(path: "repo", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "def greet():\n    return 'hi'\n".write(to: repo.appending(path: "app.py"), atomically: true, encoding: .utf8)
        for arguments in [["init", "-q", "-b", "main"], ["add", "."], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "start"]] {
            let git = Process()
            git.executableURL = URL(filePath: "/usr/bin/git")
            git.arguments = arguments
            git.currentDirectoryURL = repo
            try git.run()
            git.waitUntilExit()
        }
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: false, effort: "", context: 65536)
        let place = AgentPlace(directory: repo, instructions: "")
        let conversation = UUID()
        func turn(_ text: String, mode: ChatMode, again: Bool = false) async throws -> (text: String, asked: [String], turn: String?) {
            let deltas = try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: text)], with: target,
                                                 files: folder, again: again, place: place, mode: mode)
            var reply = "", asked: [String] = [], id: String?
            for try await delta in deltas {
                reply += delta.text
                switch delta.update {
                case .permission(let request?)?:
                    asked.append(request.action)
                    service.answer(request, .once)
                case .turn(let turn)?: id = turn
                default: break
                }
            }
            return (reply, asked, id)
        }
        // Plan: nothing changes.
        let planned = try await turn("Change greet() in app.py to return 'hello'.", mode: .plan)
        print("LIVE plan:", planned.text.prefix(160), planned.asked)
        #expect(try String(contentsOf: repo.appending(path: "app.py"), encoding: .utf8).contains("'hi'"))
        // Ask: it asks before the edit, which then shows in the diff.
        let asked = try await turn("Now do it: change greet() in app.py to return 'hello'. Reply 'done'.", mode: .ask)
        print("LIVE ask:", asked.text.prefix(120), asked.asked)
        #expect(asked.asked.contains("edit"))
        #expect(try String(contentsOf: repo.appending(path: "app.py"), encoding: .utf8).contains("'hello'"))
        let changes = await service.changes(of: conversation) ?? []
        print("LIVE changes:", changes.map { "\($0.file) +\($0.additions ?? 0) -\($0.deletions ?? 0)" })
        #expect(changes.contains { $0.file == "app.py" })
        // Undo: the file goes back.
        let id = try #require(asked.turn)
        try await service.undo(conversation, from: id)
        #expect(try String(contentsOf: repo.appending(path: "app.py"), encoding: .utf8).contains("'hi'"))
        // Auto: it writes and runs without a question, and asks before it deletes.
        let worked = try await turn("Create hello.py that prints 'hi there', then run it with python3 hello.py. Reply with what it printed.", mode: .auto)
        print("LIVE auto:", worked.text.prefix(160), worked.asked)
        #expect(worked.asked.isEmpty && worked.text.contains("hi there"))
        #expect(FileManager.default.fileExists(atPath: repo.appending(path: "hello.py").path))
        let deleted = try await turn("Now delete hello.py with the shell command: rm hello.py", mode: .auto)
        print("LIVE auto delete:", deleted.text.prefix(160), deleted.asked)
        #expect(deleted.asked.contains("shell"))
        #expect(!FileManager.default.fileExists(atPath: repo.appending(path: "hello.py").path))
    }

    @Test(.enabled(if: environment["BABY_BLUE_LIVE_OPENCODE"] != nil && environment["BABY_BLUE_LIVE_MODEL"] != nil))
    func theRealAgentReadsAProjectsDocuments() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-docs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"),
                                   command: [Self.environment["BABY_BLUE_LIVE_OPENCODE"]!])
        defer { service.stop() }
        let projects = ProjectStore(folder: folder.appending(path: "Projects"), defaults: .kept(in: folder))
        let project = projects.create(name: "Lab")
        let memo = NSAttributedString(string: "Lab memo. The access code for the cold room is ORCHID-7731.")
        try memo.data(from: NSRange(location: 0, length: memo.length),
                      documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            .write(to: folder.appending(path: "memo.docx"))
        // Past the budget of a 20K context: listed, for the agent to open.
        let filler = String(repeating: "Routine maintenance log entry, nothing notable. ", count: 700)
        try (filler + "\nThe freezer was serviced by technician Marisol Quint on 3 March.\n" + filler)
            .write(to: folder.appending(path: "log.txt"), atomically: true, encoding: .utf8)
        _ = await projects.addDocuments([folder.appending(path: "memo.docx"), folder.appending(path: "log.txt")], to: project.id)
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(Self.environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: Self.environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: false, effort: "", context: 20000)
        let question = "From the project's documents: what is the cold room's access code, and who serviced the freezer? Answer in one sentence."
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: question)], with: target,
                                             files: folder, again: false, place: projects.place(of: project.id))
        var text = "", tools: [String] = []
        for try await delta in deltas {
            text += delta.text
            if case .tool(let call)? = delta.update, call.status != .running { tools.append("\(call.name) \(call.status)") }
            if case .permission(let request?)? = delta.update { service.answer(request, .once) }
        }
        print("LIVE docs reply:", text)
        print("LIVE docs tools:", tools)
        #expect(text.contains("ORCHID-7731"))
        #expect(text.contains("Marisol Quint"))
    }
}

/// The Chat with the agent, in a window: its question as a card, then the tool call it made and
/// its answer. Pictured where `SPLASH_APP_SNAPSHOTS` names a folder.
@MainActor
struct AgentChatScreenTests {
    @Test func theChatShowsTheAgentsQuestionThenItsToolCall() async throws {
        let fake = try FakeRuntime("babyblue-agent-chat", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        let script = try #require(Bundle.module.url(forResource: "opencode_server", withExtension: "py", subdirectory: "Fakes"))
        let service = AgentService(folder: fake.root, log: fake.root.appending(path: "agent.log"),
                                   command: [OpenCodeAgentTests.python, script.path(percentEncoded: false)],
                                   base: ["PATH": "/usr/bin:/bin"])
        defer { service.stop() }
        state.chats.agent = service
        await state.launch()
        state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        state.draft.text = "Please ask before reading example.com"
        state.sendDraft()
        try await waitFor(state.chats.reply?.live.permission != nil, "the agent asks", seconds: 20)
        await Snapshot.save("agent-asks", MainView().environment(state))
        state.chats.answer(.once)
        try await waitFor(state.chats.streaming == nil, "the reply ends", seconds: 20)
        let answer = try #require(state.chats.current?.messages.last)
        #expect(answer.tools?.map(\.name) == ["webfetch"])
        #expect(answer.text == "Here is the answer.")
        await Snapshot.save("agent-answered", MainView().environment(state))
    }
}
