// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// An agent's turn of several steps, against the fake OpenCode (Fakes/opencode_server.py): what it
/// says and does kept in order, messages sent as it works, and what it asks.
@MainActor
@Suite(.serialized)
struct AgentTurnTests {
    private static func steps(_ steps: [[String: Any]]) throws -> String {
        "STEPS:" + String(decoding: try JSONSerialization.data(withJSONObject: steps), as: UTF8.self)
    }

    private static func chats() throws -> (ChatStore, AgentService, URL) {
        let (service, folder) = try OpenCodeAgentTests.service()
        let chats = ChatStore(folder: folder.appending(path: "Chats"))
        chats.agent = service
        return (chats, service, folder)
    }

    /// The requests the fake took whose path ends `suffix`.
    private static func requests(in folder: URL, ending suffix: String) -> [[String: Any]] {
        OpenCodeAgentTests.requests(in: folder).filter { ($0["path"] as? String)?.hasSuffix(suffix) == true }
    }

    // Each step's words are a paragraph of their own, and each tool call stands where the text had come to.
    @Test(.timeLimit(.minutes(1))) func whatItSaysAndDoesIsKeptInOrder() async throws {
        let (chats, service, folder) = try Self.chats()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        chats.setMode(.plan)
        let turn = try Self.steps([["think": "First.", "say": "I'll look first.", "tools": [["shell", "ls"]], "quiet": true],
                                   ["think": "Then.", "say": "Now the history.", "tools": [["shell", "git log"], ["shell", "git status"]], "quiet": true],
                                   ["say": "All done."]])
        chats.send(turn, attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let answer = try #require(chats.conversations.first?.messages.last)
        #expect(answer.text == "I'll look first.\n\nNow the history.\n\nAll done.")
        #expect(answer.reasoning == "First.\n\nThen.")
        #expect(answer.tools?.map(\.at) == [16, 34, 34])
        #expect(answer.tools?.map(\.status) == [.done, .done, .done])
        #expect(answer.reasoningTokens == 9)
        // The commands it runs get the user's environment, not OpenCode's own, with its password and the user's keys.
        let environment = try #require(Self.requests(in: folder, ending: "/environment").first?["body"] as? [String: Any])
        let variables = try #require(environment["variables"] as? [String: String])
        #expect(variables["PATH"] == "/usr/bin:/bin")
        #expect(!variables.keys.contains { $0.hasPrefix("OPENCODE") || $0.hasPrefix("XDG_") || $0.contains("KEY") })
        // Once a session: its next turn sets nothing again.
        chats.send("And now?", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        #expect(Self.requests(in: folder, ending: "/environment").count == 1)
    }

    // A message sent as the agent works reaches it before its next step, and stands in the chat where the agent read it.
    @Test(.timeLimit(.minutes(1))) func aMessageSentAsItWorksIsReadBeforeItsNextStep() async throws {
        let (chats, service, folder) = try Self.chats()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        chats.setMode(.plan)
        #expect(!chats.takesMessages)
        let turn = try Self.steps([["say": "Step one.", "tools": [["shell", "sleep 1"]], "takes": 0.7, "quiet": true],
                                   ["say": "Step two.", "tools": [["shell", "ls"]], "quiet": true], ["say": "Finished."]])
        chats.send(turn, attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.takesMessages && chats.reply?.message.tools?.isEmpty == false, "the agent works")
        var back: [ChatStore.Refused] = []
        var shown = 0
        chats.send("Do it differently", attachments: [], to: OpenCodeAgentTests.target) { back.append($0) } shown: { shown += 1 }
        // It shows at once, under the reply, and is not the chat's yet.
        #expect(shown == 1 && chats.reply?.live.queued.map(\.text) == ["Do it differently"])
        #expect(chats.conversations.first?.messages.count == 2)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let messages = try #require(chats.conversations.first?.messages)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages[1].text == "Step one." && messages[1].tools?.map(\.status) == [.done] && messages[1].stopped == nil)
        #expect(messages[2].text == "Do it differently")
        #expect(messages[3].text == "Read: Do it differently\n\nStep two.\n\nFinished.")
        #expect(messages[3].tools?.count == 1 && messages[3].tools?.first?.at == 34)
        // Each part is undone from its own message on.
        #expect(messages[1].turn == "msg_user" && messages[3].turn?.hasPrefix("msg_sent") == true)
        #expect(back.isEmpty && !chats.takesMessages)
        let prompts = Self.requests(in: folder, ending: "/prompt").compactMap { ($0["body"] as? [String: Any])?["text"] as? String }
        #expect(prompts.count == 2 && prompts.last == "Do it differently")
        // The last exchange alone goes when its turn is undone.
        chats.dropLastExchange(of: try #require(chats.conversations.first?.id))
        #expect(chats.conversations.first?.messages.map(\.text) == [turn, "Step one."])
    }

    // One sent before the agent has said anything follows what it did.
    @Test(.timeLimit(.minutes(1))) func aMessageSentBeforeItSaysAnythingFollowsWhatItDid() async throws {
        let (chats, service, folder) = try Self.chats()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        chats.setMode(.plan)
        let turn = try Self.steps([["tools": [["shell", "sleep 1"]], "takes": 0.7, "quiet": true], ["say": "Finished."]])
        chats.send(turn, attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.takesMessages && chats.reply?.message.tools?.isEmpty == false, "the agent works")
        chats.send("One more thing", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let messages = try #require(chats.conversations.first?.messages)
        // A tool call is something said: the answer keeps it, and the message follows.
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages[1].text.isEmpty && messages[1].tools?.count == 1)
        #expect(messages[3].text == "Read: One more thing\n\nFinished.")
    }

    // While the agent asks, a message is the answer: no, and what to do instead. The turn goes on.
    @Test(.timeLimit(.minutes(1))) func aMessageSentWhileItAsksIsTheAnswer() async throws {
        let (chats, service, folder) = try Self.chats()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        chats.setMode(.ask)
        let turn = try Self.steps([["say": "I'll delete it.", "tools": [["shell", "rm -rf build"]]], ["say": "Then the rest."]])
        chats.send(turn, attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.reply?.live.permission != nil, "the agent asks")
        #expect(chats.takesMessages)
        chats.send("No, keep it", attachments: [], to: OpenCodeAgentTests.target)
        #expect(chats.reply?.live.permission == nil)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        let messages = try #require(chats.conversations.first?.messages)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages[1].text == "I'll delete it." && messages[1].tools?.first?.status == .failed)
        #expect(messages[1].tools?.first?.output == "No, keep it")
        #expect(messages[2].text == "No, keep it" && messages[3].text == "Then the rest.")
        let reply = try #require(Self.requests(in: folder, ending: "/reply").first?["body"] as? [String: Any])
        #expect(reply["decision"] as? String == "reject" && reply["message"] as? String == "No, keep it")
        // No message of OpenCode's holds it: both parts are one turn of its, and go together.
        #expect(messages[3].turn == "msg_user")
        chats.dropLastExchange(of: try #require(chats.conversations.first?.id))
        #expect(chats.conversations.first?.messages.isEmpty == true)
    }

    // Stopped before the agent read it, a message comes back to the composer, and OpenCode keeps none of it.
    @Test(.timeLimit(.minutes(1))) func aMessageNeverReadComesBack() async throws {
        let (chats, service, folder) = try Self.chats()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        chats.setMode(.plan)
        let turn = try Self.steps([["say": "Working.", "tools": [["shell", "sleep 5"]], "takes": 5, "quiet": true], ["say": "Never."]])
        chats.send(turn, attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.takesMessages && chats.reply?.message.tools?.isEmpty == false, "the agent works")
        var back: [ChatStore.Refused] = []
        chats.send("Wait", attachments: [], to: OpenCodeAgentTests.target) { back.append($0) }
        try await waitFor(Self.requests(in: folder, ending: "/prompt").count == 2, "the message reaches OpenCode")
        chats.stop()
        try await waitFor(chats.streaming == nil, "the reply stops")
        #expect(back.map(\.text) == ["Wait"] && back.first?.reason == nil)
        #expect(back.first?.conversation == chats.conversations.first?.id)
        let messages = try #require(chats.conversations.first?.messages)
        #expect(messages.map(\.role) == [.user, .assistant] && messages[1].stopped == true)
        try await waitFor(OpenCodeAgentTests.requests(in: folder).contains { $0["method"] as? String == "DELETE" && ($0["path"] as? String)?.contains("/inbox/msg_sent") == true },
                          "the message is taken back")
        #expect(!Self.requests(in: folder, ending: "/interrupt").isEmpty)
        // The next message starts a turn of its own.
        chats.send("Hello", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        #expect(chats.conversations.first?.messages.last?.text == "Here is the answer.")
    }

    // A question answered no stops the turn; what was sent meanwhile and never read is the chat's next message.
    @Test(.timeLimit(.minutes(1))) func aMessageUnreadAsTheTurnIsRefusedIsSentNext() async throws {
        let (chats, service, folder) = try Self.chats()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        chats.setMode(.ask)
        let turn = try Self.steps([["say": "I'll delete it.", "tools": [["shell", "rm -rf build"]]], ["say": "Never."]])
        chats.send(turn, attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.reply?.live.permission != nil, "the agent asks")
        // A document alone says nothing to the question, which goes on waiting.
        let attachment = Attachment(kind: .document, type: "text/markdown", bytes: 5, name: "notes.md")
        #expect(attachment.write(Data("notes".utf8), in: chats.attachments))
        chats.send("", attachments: [attachment], to: OpenCodeAgentTests.target)
        #expect(chats.reply?.live.permission != nil && chats.reply?.live.queued.count == 1)
        try await waitFor(Self.requests(in: folder, ending: "/prompt").count == 2, "the message reaches OpenCode")
        chats.answer(.reject)
        try await waitFor(chats.conversations.first?.messages.count == 4 && chats.streaming == nil, "the next turn ends", seconds: 20)
        let messages = try #require(chats.conversations.first?.messages)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages[1].tools?.first?.status == .failed && messages[2].attachments?.count == 1)
        #expect(messages[3].text == "Here is the answer.")
        // Taken back from the turn that stopped, and sent as a turn of its own.
        #expect(OpenCodeAgentTests.requests(in: folder).contains { $0["method"] as? String == "DELETE" && ($0["path"] as? String)?.contains("/inbox/") == true })
        #expect(Self.requests(in: folder, ending: "/prompt").count == 3)
    }

    /// What a turn of `steps` in `mode` asked the user, each question answered `decision`, and the
    /// answers the server took, in order.
    private static func turn(_ steps: [[String: Any]], mode: ChatMode, answering decision: AgentClient.Decision = .once)
        async throws -> (asked: [PermissionRequest], replies: [String], text: String) {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let place = AgentPlace(directory: folder.appending(path: "project", directoryHint: .isDirectory), instructions: "")
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: try Self.steps(steps))],
                                             with: OpenCodeAgentTests.target, files: folder, again: false, place: place, mode: mode)
        var asked: [PermissionRequest] = []
        var text = ""
        for try await delta in deltas {
            text += delta.text
            if case .permission(let request?)? = delta.update {
                asked.append(request)
                service.answer(request, decision)
            }
        }
        let replies = Self.requests(in: folder, ending: "/reply").compactMap { ($0["body"] as? [String: Any])?["decision"] as? String }
        return (asked, replies, text)
    }

    // A command in a folder outside the project's is asked about once, as the command it is.
    @Test(.timeLimit(.minutes(1))) func aCommandOutsideTheFolderIsAskedAboutOnce() async throws {
        let outside: [String: Any] = ["say": "There.", "tools": [["shell", "make"]], "outside": "/usr/share/dict", "workdir": "/usr/share/dict"]
        let asked = try await Self.turn([outside, ["say": "Done."]], mode: .ask)
        #expect(asked.asked.count == 1 && asked.replies == ["once", "once"])
        let question = try #require(asked.asked.first)
        #expect(question.action == "external_directory" && question.command == "make")
        let card = TranscriptMessage.Permission(question)
        #expect(card.title == "Run a command outside the project’s folder?" && card.detail == "make")
        #expect(asked.text == "There.\n\nDone.")
        // Always there, and always that command.
        #expect(try await Self.turn([outside], mode: .ask, answering: .always).replies == ["always", "always"])
        // No is no to the command: the turn stops, and nothing is asked again.
        let refused = try await Self.turn([outside, ["say": "Done."]], mode: .ask, answering: .reject)
        #expect(refused.asked.count == 1 && refused.replies == ["reject"] && refused.text == "There.")
    }

    // A change in a folder outside the project's asks once: "always" is to that folder, for the chat, by the
    // app's own review, and a yes to this one for OpenCode. It is kept, and gone with the chat.
    @Test(.timeLimit(.minutes(1))) func aFolderOutsideIsTheChatsToChangeOnceAllowed() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let place = AgentPlace(directory: folder.appending(path: "project", directoryHint: .isDirectory), instructions: "")
        let conversation = UUID()
        let changes: [String: Any] = ["tools": [["edit", "/usr/share/dict/notes.txt"]], "outside": "/usr/share/dict"]
        var asked: [PermissionRequest] = []
        for _ in 0..<2 {
            let deltas = try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: try Self.steps([changes]))],
                                                 with: OpenCodeAgentTests.target, files: folder, again: false, place: place, mode: .auto)
            for try await delta in deltas {
                if case .permission(let request?)? = delta.update {
                    asked.append(request)
                    service.answer(request, .always)
                }
            }
        }
        #expect(asked.map(\.folders) == [["/usr/share/dict"]] && asked.first?.why == AutoReview.Reason.outside)
        let card = TranscriptMessage.Permission(try #require(asked.first))
        #expect(card.always == "Always Allow Here" && card.note == "Always Allow Here lets this chat change files in /usr/share/dict without asking again.")
        let replies = Self.requests(in: folder, ending: "/reply").compactMap { ($0["body"] as? [String: Any])?["decision"] as? String }
        #expect(replies == ["once", "once", "once", "once"])
        #expect(service.trustedFolders(of: conversation) == ["/usr/share/dict"])
        // Kept for the chat, and for no other.
        let again = AgentService(folder: folder, log: folder.appending(path: "agent.log"), command: [])
        #expect(again.trustedFolders(of: conversation) == ["/usr/share/dict"] && again.trustedFolders(of: UUID()).isEmpty)
        again.forget([conversation])
        #expect(AgentService(folder: folder, log: folder.appending(path: "agent.log"), command: []).trustedFolders(of: conversation).isEmpty)
        // A question about anything else keeps its "always" as OpenCode's own.
        let other = TranscriptMessage.Permission(PermissionRequest(id: "p", session: "s", action: "shell", resources: ["curl x"], patch: nil))
        #expect(other.always == "Always Allow" && other.note == nil)
    }

    // Accept Edits and Auto answer what only looks, wherever it looks, and say why they ask of the rest.
    @Test(.timeLimit(.minutes(1))) func lookingOutsideTheFolderGoesAheadWhereTheAppAnswers() async throws {
        let looks: [String: Any] = ["say": "There.", "tools": [["shell", "ls -la"]], "outside": "/usr/share/dict", "workdir": "/usr/share/dict"]
        for mode in [ChatMode.edits, .auto] {
            let asked = try await Self.turn([looks, ["say": "Done."]], mode: mode)
            #expect(asked.asked.isEmpty && asked.replies == ["once", "once"] && asked.text == "There.\n\nDone.", "\(mode)")
        }
        let deletes: [String: Any] = ["tools": [["shell", "rm words"]], "outside": "/usr/share/dict", "workdir": "/usr/share/dict"]
        let asked = try await Self.turn([deletes], mode: .auto)
        #expect(asked.asked.count == 1 && asked.asked.first?.why == AutoReview.Reason.deletes && asked.replies == ["once", "once"])
        #expect(TranscriptMessage.Permission(try #require(asked.asked.first)).title == "Run a command outside the project’s folder? It deletes files.")
        // A change there asks for its folder, and is then that call's to make.
        let changes: [String: Any] = ["tools": [["edit", "/usr/share/dict/notes.txt"]], "outside": "/usr/share/dict"]
        let changed = try await Self.turn([changes], mode: .edits)
        #expect(changed.asked.map(\.action) == ["external_directory"] && changed.asked.first?.why == AutoReview.Reason.outside)
        #expect(changed.asked.first?.command == nil && changed.replies == ["once", "once"])
        // In the folder, Accept Edits changes files and asks before it runs a program.
        let works = try await Self.turn([["tools": [["edit", "a.txt"], ["shell", "git status"], ["shell", "swift build"], ["edit", ".env"]]]], mode: .edits)
        #expect(works.asked.map(\.resources) == [["swift build"], [".env"]])
        #expect(works.asked.map(\.why) == [nil, AutoReview.Reason.secrets])
    }
}

/// What the agent's server and its sessions are started with.
@MainActor
@Suite(.serialized)
struct AgentStartTests {
    // A folder of the user's that is gone is said to be, not made again empty for the agent to work in.
    @Test(.timeLimit(.minutes(1))) func aProjectsFolderThatIsGoneIsSaidToBe() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let gone = folder.appending(path: "moved-away", directoryHint: .isDirectory)
        let history = [ChatMessage(role: .user, text: "Hello")]
        await #expect(throws: AgentService.Failure.self) {
            _ = try await service.reply(to: UUID(), history: history, with: OpenCodeAgentTests.target, files: folder, again: false,
                                        place: AgentPlace(directory: gone, instructions: "", own: false))
        }
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        // One the app keeps is made as it is needed.
        for try await _ in try await service.reply(to: UUID(), history: history, with: OpenCodeAgentTests.target, files: folder, again: false,
                                                   place: AgentPlace(directory: gone, instructions: "")) {}
        #expect(FileManager.default.fileExists(atPath: gone.path))
    }

    // While a turn runs, OpenCode stays as it is: started again for a setting changed, the turn would end with it.
    @Test(.timeLimit(.minutes(1))) func aSettingChangedAsATurnRunsWaitsForItsEnd() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let steps = #"STEPS:[{"say":"Working.","tools":[["shell","sleep 1"]],"takes":0.8,"quiet":true},{"say":"Done."}]"#
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: steps)], with: OpenCodeAgentTests.target,
                                             files: folder, again: false)
        let before = try #require(service.client?.url)
        service.searchKey = "a-new-key"
        let during = try await service.ensure(OpenCodeAgentTests.target)
        #expect(during.url == before)
        var text = ""
        for try await delta in deltas { text += delta.text }
        #expect(text == "Working.\n\nDone.")
        // Once it has ended, the setting takes effect.
        let after = try await service.ensure(OpenCodeAgentTests.target)
        #expect(after.url != before)
    }

    // The login shell's PATH is read up to its own line, and a shell that never gives it is not waited for long.
    @Test(.timeLimit(.minutes(1))) func theLoginPathIsReadWithoutWaitingOnTheShell() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "login-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func shell(_ name: String, _ script: String) throws -> String {
            let file = folder.appending(path: name)
            try "#!/bin/sh\n\(script)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file.path
        }
        #expect(await LoginPath.read(shell: "/bin/zsh")?.contains("/usr/bin") == true)
        // A job its startup files leave running holds its output open: the PATH is had all the same, at once.
        let started = ContinuousClock.now
        let held = try shell("held", "printf '\\n__BABY_BLUE_PATH__/held/bin\\n'; sleep 30 &\nwait")
        #expect(await LoginPath.read(shell: held, timeout: .seconds(20)) == "/held/bin")
        #expect(ContinuousClock.now - started < .seconds(10))
        // One that says nothing and ignores being asked to end is not waited for past the limit.
        let silent = try shell("silent", "trap '' TERM; sleep 30")
        #expect(await LoginPath.read(shell: silent, timeout: .seconds(1)) == nil)
        #expect(ContinuousClock.now - started < .seconds(20))
    }
}
