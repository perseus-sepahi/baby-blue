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
        #expect(Set(agents.keys) == ["chat", "code-ask", "code-edits", "code-plan"])
        func effect(_ mode: ChatMode, _ action: String) -> String? {
            mode.rules.last { ($0.action == action || $0.action == "*") && $0.resource == "*" }?.effect
        }
        #expect(effect(.ask, "edit") == "ask" && effect(.ask, "shell") == "ask" && effect(.ask, "read") == "allow")
        #expect(effect(.edits, "edit") == "allow" && effect(.edits, "shell") == "ask")
        #expect(effect(.plan, "edit") == "deny" && effect(.plan, "shell") == "deny" && effect(.plan, "grep") == "allow")
        #expect(effect(.chat, "edit") == "deny" && effect(.chat, "webfetch") == "ask")
        // The web asks in every mode, and a subagent, under rules of its own, works in none.
        #expect(ChatMode.allCases.allSatisfy { effect($0, "websearch") == "ask" })
        #expect(ChatMode.allCases.allSatisfy { effect($0, "subagent") == "deny" })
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
    }
}
