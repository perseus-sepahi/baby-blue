// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// Code modes: their agents and rules, a mode switched mid-conversation, and undoing a turn.
@MainActor
struct CodeModeTests {
    @Test func eachModeIsAnAgentWithItsRules() throws {
        let configuration = AgentConfiguration(server: URL(string: "http://127.0.0.1:8000")!, model: "M", apiKey: nil,
                                               context: nil, acceptsImages: false)
        let config = try #require(try JSONSerialization.jsonObject(with: configuration.json) as? [String: Any])
        let agents = try #require(config["agents"] as? [String: Any])
        #expect(Set(agents.keys) == ["chat", "code-ask", "code-edits", "code-auto", "code-plan"])
        func effect(_ mode: ChatMode, _ action: String) -> String? {
            mode.rules.last { ($0.action == action || $0.action == "*") && $0.resource == "*" }?.effect
        }
        #expect(effect(.ask, "edit") == "ask" && effect(.ask, "shell") == "ask" && effect(.ask, "read") == "allow")
        // In Accept Edits a change is asked too, of the app, which answers all but those to git's files and files of keys.
        #expect(effect(.edits, "edit") == "ask" && effect(.edits, "shell") == "ask" && ChatMode.edits.review == .edits)
        #expect(ChatMode.auto.review == .auto && ChatMode.ask.review == nil && ChatMode.plan.review == nil && ChatMode.chat.review == nil)
        #expect(effect(.plan, "edit") == "deny" && effect(.plan, "shell") == "deny" && effect(.plan, "grep") == "allow")
        #expect(effect(.chat, "edit") == "deny" && effect(.chat, "webfetch") == "ask")
        // The web asks in every mode, and a subagent, under rules of its own, works in none.
        #expect(ChatMode.allCases.allSatisfy { effect($0, "websearch") == "ask" })
        #expect(ChatMode.allCases.allSatisfy { effect($0, "subagent") == "deny" })
        // In Auto everything that changes something is asked, of the app, which answers what it can.
        #expect(["edit", "shell", "external_directory", "codemode"].allSatisfy { effect(.auto, $0) == "ask" })
        // OpenCode's questions are forms, which the app doesn't show: the model asks in its reply.
        #expect(ChatMode.allCases.allSatisfy { effect($0, "question") == "deny" })
        // A tool not named here asks where code acts, and is refused where it doesn't.
        #expect(effect(.ask, "codemode") == "ask" && effect(.edits, "codemode") == "ask")
        #expect(effect(.plan, "codemode") == "deny" && effect(.chat, "codemode") == "deny")
    }

    @Test func aModeSwitchedMidConversationReachesItsSession() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let chats = ChatStore(folder: folder.appending(path: "Chats"))
        chats.agent = service
        chats.setMode(.ask)
        #expect(chats.mode == .ask)
        chats.send("Add a test", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let id = try #require(chats.conversations.first?.id)
        #expect(chats.conversations.first?.mode == .ask)
        #expect(chats.conversations.first?.messages.last?.turn == "msg_user")
        chats.setMode(.plan)
        chats.send("Now just plan", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let requests = OpenCodeAgentTests.requests(in: folder)
        let created = try #require(requests.first { $0["path"] as? String == "/api/session" }?["body"] as? [String: Any])
        #expect(created["agent"] as? String == "code-ask")
        #expect(requests.contains { $0["path"] as? String == "/api/session/ses_fake1/agent"
            && ($0["body"] as? [String: Any])?["agent"] as? String == "code-plan" })
        // Undoing the last turn reverts it in OpenCode and takes it out of the chat.
        try await service.undo(id, from: "msg_user")
        chats.dropLastExchange(of: id)
        #expect(chats.conversations.first?.messages.count == 2)
        let after = OpenCodeAgentTests.requests(in: folder)
        #expect(after.contains { $0["path"] as? String == "/api/session/ses_fake1/revert/stage"
            && ($0["body"] as? [String: Any])?["files"] as? Bool == true })
        #expect(after.contains { $0["path"] as? String == "/api/session/ses_fake1/revert/commit" })
    }

    /// What a turn in `mode` asked the user, in order, each question allowed once, and the replies
    /// the server took.
    private static func turn(_ actions: [[String]], mode: ChatMode, current: (@MainActor () -> ChatMode)? = nil)
        async throws -> (asked: [PermissionRequest], replies: [String]) {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let place = AgentPlace(directory: folder.appending(path: "project", directoryHint: .isDirectory), instructions: "")
        let text = "ACTIONS:" + String(decoding: try JSONEncoder().encode(actions), as: UTF8.self)
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: text)], with: OpenCodeAgentTests.target,
                                             files: folder, again: false, place: place, mode: mode, current: current)
        var asked: [PermissionRequest] = []
        for try await delta in deltas {
            if case .permission(let request?)? = delta.update {
                asked.append(request)
                service.answer(request, .once)
            }
        }
        let replies = OpenCodeAgentTests.requests(in: folder).compactMap { $0["path"] as? String }.filter { $0.hasSuffix("/reply") }
        return (asked, replies.map { $0.components(separatedBy: "/")[5] })
    }

    // Tools run at once ask together; only the last question showed, and the turn waited for good.
    @Test(.timeLimit(.minutes(1))) func questionsAskedTogetherAreEachAsked() async throws {
        let (asked, replies) = try await Self.turn([["edit", "a.txt"], ["edit", "b.txt"], ["shell", "ls"]], mode: .ask)
        #expect(asked.map(\.resources) == [["a.txt"], ["b.txt"], ["ls"]])
        #expect(asked.allSatisfy { $0.why == nil })
        #expect(replies == ["per_0", "per_1", "per_2"])
    }

    @Test(.timeLimit(.minutes(1))) func autoAsksOnlyAboutWhatItDoesNotFindSafe() async throws {
        let actions = [["edit", "a.txt"], ["shell", "rm -rf /nowhere-baby-blue/build"], ["shell", "swift test"], ["webfetch", "https://example.com"],
                       ["external_directory", "/tmp/*"]]
        let (asked, replies) = try await Self.turn(actions, mode: .auto)
        #expect(asked.map(\.resources) == [["rm -rf /nowhere-baby-blue/build"], ["https://example.com"], ["/tmp/*"]])
        #expect(asked.first?.why == AutoReview.Reason.deletes)
        #expect(TranscriptMessage.Permission(try #require(asked.first)).title == "Run a command? It deletes files.")
        #expect(Set(replies) == ["per_0", "per_1", "per_2", "per_3", "per_4"])
        // Out of Auto as the turn runs, everything asks.
        let left = try await Self.turn(actions, mode: .auto, current: { .ask })
        #expect(left.asked.count == 5)
        // Accept Edits answers the change, and asks plainly about a program.
        let edits = try await Self.turn(actions, mode: .edits)
        #expect(edits.asked.map(\.resources) == [["rm -rf /nowhere-baby-blue/build"], ["swift test"], ["https://example.com"], ["/tmp/*"]])
        #expect(edits.asked.map(\.why) == [AutoReview.Reason.deletes, nil, nil, nil])
    }

    // A form nothing here shows is taken back, and the turn goes on.
    @Test(.timeLimit(.minutes(1))) func aFormDoesNotHoldTheTurn() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: "a form")],
                                             with: OpenCodeAgentTests.target, files: folder, again: false)
        var text = ""
        for try await delta in deltas { text += delta.text }
        #expect(text == "Here is the answer.")
        #expect(OpenCodeAgentTests.requests(in: folder).contains { $0["method"] as? String == "DELETE" && ($0["path"] as? String)?.hasSuffix("/form/frm_1") == true })
    }

    // The composer's effort goes with the session, and with a change of it.
    @Test func theEffortChosenReachesTheModel() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let conversation = UUID()
        for effort in ["xhigh", "xhigh", "none", ""] {
            let target = ChatTarget(url: OpenCodeAgentTests.target.url, model: "M", acceptsImages: false, effort: effort)
            for try await _ in try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: "Hi")], with: target,
                                                       files: folder, again: false) {}
        }
        let requests = OpenCodeAgentTests.requests(in: folder)
        func variants(_ path: String) -> [String] {
            requests.filter { $0["path"] as? String == path }
                .map { (($0["body"] as? [String: Any])?["model"] as? [String: Any])?["variant"] as? String ?? "default" }
        }
        #expect(variants("/api/session") == ["xhigh"])
        #expect(variants("/api/session/ses_fake1/model") == ["none", "default"])
    }

    // The app opened again on a code chat: its changes show, and its last turn can be undone,
    // before a first message starts OpenCode.
    @Test func changesAndUndoStartTheAgent() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let conversation = UUID()
        for try await _ in try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: "Hi")],
                                                   with: OpenCodeAgentTests.target, files: folder, again: false) {}
        service.stop()
        #expect(await service.changes(of: conversation) == nil)
        #expect(await service.changes(of: conversation, with: OpenCodeAgentTests.target)?.map(\.file) == ["notes.md"])
        service.stop()
        try await service.undo(conversation, from: "msg_user", with: OpenCodeAgentTests.target)
        // A chat with no session starts nothing.
        service.stop()
        #expect(await service.changes(of: UUID(), with: OpenCodeAgentTests.target) == nil && service.phase == .stopped)
    }

    @Test func theChangesPanelKnowsAGitRepositoryAndTheFilesNamed() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "code-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "src"), withIntermediateDirectories: true)
        #expect(!ChangesPanel.isGitRepository(folder.appending(path: "src")))
        try FileManager.default.createDirectory(at: folder.appending(path: ".git"), withIntermediateDirectories: true)
        #expect(ChangesPanel.isGitRepository(folder.appending(path: "src")))
        var answer = ChatMessage(role: .assistant, text: "Done")
        answer.tools = [ToolCall(id: "1", name: "edit", input: #"{"path":"app.py"}"#, status: .done),
                        ToolCall(id: "2", name: "read", input: #"{"path":"README.md"}"#, status: .done),
                        ToolCall(id: "3", name: "write", input: #"{"path":"NOTES.md"}"#, status: .done),
                        ToolCall(id: "4", name: "edit", input: #"{"path":"app.py"}"#, status: .done)]
        let conversation = Conversation(messages: [ChatMessage(role: .user, text: "Go"), answer])
        #expect(ChangesPanel.filesNamed(by: conversation) == ["app.py", "NOTES.md"])
    }
}

/// The code view, pictured where `SPLASH_APP_SNAPSHOTS` names a folder: a code conversation with
/// its changes beside it.
@MainActor
struct CodeScreenTests {
    @Test func aCodeConversationShowsItsChanges() async throws {
        let fake = try FakeRuntime("babyblue-code", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let repo = fake.root.appending(path: "my-app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        let state = fake.state()
        defer { state.quit() }
        let script = try #require(Bundle.module.url(forResource: "opencode_server", withExtension: "py", subdirectory: "Fakes"))
        let service = AgentService(folder: fake.root, log: fake.root.appending(path: "agent.log"),
                                   command: [OpenCodeAgentTests.python, script.path(percentEncoded: false)], base: ["PATH": "/usr/bin:/bin"])
        defer { service.stop() }
        state.agent = service
        await state.launch()
        state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        let project = state.projects.create(name: "My App", folder: repo)
        state.openProject(project.id)
        state.chats.setMode(.edits)
        state.draft.text = "Add a second line to notes.md"
        state.sendDraft()
        try await waitFor(state.chats.streaming == nil && state.chats.current != nil, "the reply ends", seconds: 20)
        #expect(state.chats.current?.mode == .edits)
        #expect(state.folder(of: try #require(state.chats.current)).lastPathComponent == "my-app")
        // The panel's list, as it loads it.
        let changes = await service.changes(of: try #require(state.chats.current?.id))
        #expect(changes?.map(\.file) == ["notes.md"])
        await Snapshot.save("code-changes", size: CGSize(width: 1300, height: 780), MainView().environment(state)) { _ in
            try? await Task.sleep(for: .seconds(1))
        }
        // Auto: the edit goes ahead, and deleting asks, saying why.
        state.chats.setMode(.auto)
        #expect(state.chats.mode.title == "Code · Auto")
        state.draft.text = #"ACTIONS:[["edit", "a.txt"], ["shell", "rm -rf /nowhere-baby-blue/build"]]"#
        state.sendDraft()
        try await waitFor(state.chats.reply?.live.permission != nil, "Auto asks", seconds: 20)
        #expect(state.chats.reply?.live.permission?.resources == ["rm -rf /nowhere-baby-blue/build"])
        #expect(state.chats.reply?.live.permission?.why == AutoReview.Reason.deletes)
        await Snapshot.save("code-auto-asks", size: CGSize(width: 1300, height: 780), MainView().environment(state)) { _ in
            try? await Task.sleep(for: .seconds(1))
        }
        state.chats.answer(.once)
        try await waitFor(state.chats.streaming == nil, "the reply ends", seconds: 20)
    }

    // As the agent works, the message box sends: the message waits under the reply, the agent reads it
    // before its next step, and the chat shows what it said and did in the order it came.
    @Test func aMessageIsSentFromTheMessageBoxAsTheAgentWorks() async throws {
        let fake = try FakeRuntime("babyblue-steer", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let repo = fake.root.appending(path: "my-app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        let state = fake.state()
        defer { state.quit() }
        let script = try #require(Bundle.module.url(forResource: "opencode_server", withExtension: "py", subdirectory: "Fakes"))
        let service = AgentService(folder: fake.root, log: fake.root.appending(path: "agent.log"),
                                   command: [OpenCodeAgentTests.python, script.path(percentEncoded: false)], base: ["PATH": "/usr/bin:/bin"])
        defer { service.stop() }
        state.agent = service
        await state.launch()
        state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        state.openProject(state.projects.create(name: "My App", folder: repo).id)
        state.chats.setMode(.auto)
        #expect(!state.chats.takesMessages)
        state.draft.text = """
            STEPS:[{"say":"I'll look at the project first.","tools":[["shell","ls -la"],["shell","git status --short"]]},\
            {"say":"The tests next, which take a while.","tools":[["shell","swift test"]],"takes":2.5},\
            {"say":"They pass. One file needs a small change.","tools":[["edit","notes.md"]]},{"say":"All done: the notes are updated."}]
            """
        state.sendDraft()
        try await waitFor(state.chats.takesMessages && state.chats.reply?.message.tools?.count == 3, "the agent works", seconds: 20)
        // Send is there for a message written, though a reply streams.
        #expect(!state.canSendDraft)
        state.draft.text = "Also add today's date to the notes."
        #expect(state.canSendDraft)
        state.sendDraft()
        #expect(state.draft.text.isEmpty && state.chats.reply?.live.queued.map(\.text) == ["Also add today's date to the notes."])
        await Snapshot.save("code-message-while-working", size: CGSize(width: 1300, height: 780), MainView().environment(state)) { _ in
            try? await Task.sleep(for: .seconds(0.6))
        }
        try await waitFor(state.chats.streaming == nil, "the reply ends", seconds: 30)
        let messages = try #require(state.chats.current?.messages)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages[1].text == "I'll look at the project first.\n\nThe tests next, which take a while.")
        #expect(messages[1].tools?.map(\.at) == [31, 31, 68] && messages[2].text == "Also add today's date to the notes.")
        #expect(messages[3].text.hasPrefix("Read: Also add today's date to the notes.\n\nThey pass."))
        await Snapshot.save("code-in-order", size: CGSize(width: 1300, height: 780), MainView().environment(state)) { _ in
            try? await Task.sleep(for: .seconds(1))
        }
    }
}
