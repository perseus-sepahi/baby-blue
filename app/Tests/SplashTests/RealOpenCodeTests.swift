// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// The agent with the real OpenCode, its model a script (Fakes/scripted_model.py) that makes
/// exactly the tool calls a test names: what the fake OpenCode only plays as it was seen to go is
/// here what OpenCode does. Runs when `BABY_BLUE_REAL_OPENCODE` names OpenCode's binary, as
/// `/Applications/Baby Blue.app/Contents/Resources/opencode/opencode`.
@MainActor
@Suite(.serialized)
struct RealOpenCodeTests {
    nonisolated static let binary = ProcessInfo.processInfo.environment["BABY_BLUE_REAL_OPENCODE"]

    /// The real OpenCode, a chat store over it, a project's folder, and the model that plays `script`.
    @MainActor private final class Bench {
        let folder: URL
        let project: URL
        let service: AgentService
        let chats: ChatStore
        let target: ChatTarget
        private let model: Process
        private let log: URL

        init(_ script: [[String: Any]], mode: ChatMode) throws {
            folder = FileManager.default.temporaryDirectory.appending(path: "real-\(UUID().uuidString)")
            project = folder.appending(path: "project", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try Data("# Notes\n".utf8).write(to: project.appending(path: "notes.md"))
            let played = folder.appending(path: "script.json")
            try JSONSerialization.data(withJSONObject: script).write(to: played)
            log = folder.appending(path: "model.jsonl")
            let port = AgentService.freePort()
            model = Process()
            model.executableURL = URL(filePath: "/usr/bin/python3")
            model.arguments = [try #require(Bundle.module.url(forResource: "scripted_model", withExtension: "py", subdirectory: "Fakes")).path,
                               String(port), played.path, log.path]
            try model.run()
            service = AgentService(folder: folder, log: folder.appending(path: "agent.log"), command: [RealOpenCodeTests.binary!],
                                   base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
                                          "SHELL": "/bin/zsh", "USER": NSUserName()])
            chats = ChatStore(folder: folder.appending(path: "Chats"))
            chats.agent = service
            let directory = project
            chats.place = { _ in AgentPlace(directory: directory, instructions: "") }
            chats.setMode(mode)
            target = ChatTarget(url: URL(string: "http://127.0.0.1:\(port)")!, model: "M", acceptsImages: false, effort: "", context: 65536)
        }

        func end() {
            service.stop()
            model.terminate()
            try? FileManager.default.removeItem(at: folder)
        }

        /// What OpenCode sent the model at each of its calls: the roles of the conversation's messages.
        var calls: [[String]] {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                .filter { !(($0["tools"] as? [String]) ?? []).isEmpty }.compactMap { $0["roles"] as? [String] }
        }

        /// The last message of the conversation as the model was last sent it.
        var lastSent: String {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            let entries = text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            let last = (entries.last { !(($0["tools"] as? [String]) ?? []).isEmpty }?["last"] as? [[String: Any]])?.last
            return (last?["content"] as? String) ?? String(describing: last?["content"] ?? "")
        }
    }

    /// A folder that stands for a home, with a made-up file where keys would be kept.
    private static let pretended: URL = {
        let home = FileManager.default.temporaryDirectory.appending(path: "real-home-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: home.appending(path: ".ssh"), withIntermediateDirectories: true)
        try? Data("# made for a test\n".utf8).write(to: home.appending(path: ".ssh/config"))
        return home
    }()

    private static func shell(_ command: String, say: String? = nil, in workdir: String? = nil) -> [String: Any] {
        var arguments: [String: Any] = ["command": command]
        arguments["workdir"] = workdir
        var step: [String: Any] = ["tool": "shell", "args": arguments]
        step["say"] = say
        return step
    }

    // What it says and does comes in order, and commands that only look go ahead in Accept Edits, in the folder and out of it.
    @Test(.enabled(if: binary != nil), .timeLimit(.minutes(2))) func commandsThatOnlyLookGoAheadAndShowInOrder() async throws {
        let bench = try Bench([
            Self.shell("ls -la", say: "I'll look first."),
            Self.shell("git log --oneline -20 2>&1 | head -5; ls | wc -l", say: "Now the history."),
            Self.shell("ls | head -3", in: "/usr/share/dict"),
            Self.shell("cd /usr/share/dict && L=words; wc -l $L; N=$(grep -c a $L); echo $((N+1)) ; for f in web2 web2a; do head -1 $f; done"),
            Self.shell("cat <<'EOF' > made.txt\nmade by a command\nEOF\ncat made.txt", say: "And a file."),
            ["text": "All done."],
        ], mode: .edits)
        defer { bench.end() }
        var asked: [String] = []
        bench.chats.send("Look around.", attachments: [], to: bench.target)
        while bench.chats.streaming != nil {
            if let request = bench.chats.reply?.live.permission {
                asked.append("\(request.action) \(request.resources)")
                bench.chats.answer(.once)
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        let answer = try #require(bench.chats.conversations.first?.messages.last)
        print("REAL order:", answer.text.debugDescription, answer.tools?.map { "\($0.at ?? -1) \($0.status) \($0.input)" } ?? [])
        #expect(asked.isEmpty, "\(asked)")
        #expect(answer.error == nil && answer.text == "I'll look first.\n\nNow the history.\n\nAnd a file.\n\nAll done.")
        #expect(answer.tools?.map(\.status) == [.done, .done, .done, .done, .done])
        #expect(answer.tools?.map(\.at) == [16, 34, 34, 34, 47])
        #expect(answer.tools?.last?.output.contains("made by a command") == true)
        #expect(FileManager.default.fileExists(atPath: bench.project.appending(path: "made.txt").path))
        #expect(answer.tools?[3].output.contains("words") == true)
    }

    // What does more than look asks, once, with why; and what it runs has none of OpenCode's own environment.
    @Test(.enabled(if: binary != nil), .timeLimit(.minutes(2))) func whatDoesMoreAsksOnceAndRunsInTheUsersEnvironment() async throws {
        let bench = try Bench([
            Self.shell("env | cut -d= -f1 | sort | tr '\\n' ' '"),
            Self.shell("touch made-there.txt; rm made-there.txt", in: NSTemporaryDirectory()),
            Self.shell("swift --version | head -1 && touch a.txt && echo hi > b.txt"),
            ["tool": "write", "args": ["path": "c.txt", "content": "written\n"]],
            ["tool": "edit", "args": ["path": "notes.md", "oldString": "# Notes", "newString": "# Notes, edited"]],
            ["tool": "write", "args": ["path": ".git/hooks/pre-commit", "content": "#!/bin/sh\n"]],
            ["tool": "write", "args": ["path": NSTemporaryDirectory() + "real-outside-\(UUID().uuidString).txt", "content": "outside\n"]],
            ["tool": "read", "args": ["path": "/usr/share/dict/README"]],
            // A file made for the test, in a folder named as the one keys are kept in: nothing of the user's.
            ["tool": "read", "args": ["path": Self.pretended.appending(path: ".ssh/config").path]],
            ["text": "Done."],
        ], mode: .auto)
        defer { bench.end() }
        var asked: [PermissionRequest] = []
        bench.chats.send("Do things.", attachments: [], to: bench.target)
        while bench.chats.streaming != nil {
            if let request = bench.chats.reply?.live.permission {
                asked.append(request)
                bench.chats.answer(.once)
                try await waitFor(bench.chats.reply?.live.permission?.id != request.id, "the answer is taken")
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        let answer = try #require(bench.chats.conversations.first?.messages.last)
        print("REAL asked:", asked.map { "\($0.action) \($0.resources) why=\($0.why ?? "-") command=\($0.command ?? "-")" })
        print("REAL env:", answer.tools?.first?.output ?? "")
        print("REAL tools:", answer.tools?.map { "\($0.name) \($0.status) \($0.input.prefix(80)) -> \($0.output.prefix(200))" } ?? [])
        // Showing the environment asks, as it may show keys; a command that deletes, outside the folder, asks once;
        // a change to git's own files asks, and so does reading where keys are kept. A file in the folder for what
        // doesn't last is no one's to ask about, nor is reading what isn't private.
        #expect(asked.map(\.why) == [AutoReview.Reason.keys, AutoReview.Reason.deletes, AutoReview.Reason.gitFiles, AutoReview.Reason.secrets])
        #expect(asked.map(\.action) == ["shell", "external_directory", "edit", "external_directory"])
        #expect(asked.count > 1 && asked[1].command?.hasPrefix("touch made-there.txt") == true)
        let environment = try #require(answer.tools?.first?.output)
        #expect(environment.contains("HOME") && environment.contains("PATH"))
        #expect(!environment.contains("OPENCODE_SERVER_PASSWORD") && !environment.contains("XDG_"))
        #expect(answer.tools?.map(\.status).filter { $0 != .done }.count ?? 9 <= 1)
        #expect(FileManager.default.fileExists(atPath: bench.project.appending(path: "b.txt").path))
        #expect(FileManager.default.fileExists(atPath: bench.project.appending(path: "c.txt").path))
        #expect((try? String(contentsOf: bench.project.appending(path: "notes.md"), encoding: .utf8))?.hasPrefix("# Notes, edited") == true)
        try? FileManager.default.removeItem(at: Self.pretended)
    }

    // A message sent as it works is read before its next step; one sent as it asks is the answer, and the turn goes on.
    @Test(.enabled(if: binary != nil), .timeLimit(.minutes(2))) func aMessageSentAsItWorksReachesTheModelMidTurn() async throws {
        let bench = try Bench([
            Self.shell("sleep 2; echo one", say: "Step one."),
            Self.shell("echo two", say: "Step two."),
            Self.shell("rm -rf build", say: "Step three."),
            ["text": "Finished."],
        ], mode: .auto)
        defer { bench.end() }
        bench.chats.send("Do the task.", attachments: [], to: bench.target)
        try await waitFor(bench.chats.takesMessages && bench.chats.reply?.message.tools?.isEmpty == false, "the agent works", seconds: 30)
        bench.chats.send("Do it differently", attachments: [], to: bench.target)
        #expect(bench.chats.reply?.live.queued.count == 1)
        // It asks before it deletes: a message then is the answer.
        try await waitFor(bench.chats.reply?.live.permission != nil, "the agent asks", seconds: 30)
        #expect(bench.chats.reply?.live.permission?.why == AutoReview.Reason.deletes)
        bench.chats.send("No, keep the build", attachments: [], to: bench.target)
        try await waitFor(bench.chats.streaming == nil, "the reply ends", seconds: 30)
        let messages = try #require(bench.chats.conversations.first?.messages)
        print("REAL steer:", messages.map { "\($0.role) \($0.text.debugDescription) \($0.tools?.map { "\($0.status)" } ?? [])" })
        print("REAL calls:", bench.calls)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant, .user, .assistant])
        #expect(messages[1].text == "Step one." && messages[1].tools?.map(\.status) == [.done])
        #expect(messages[2].text == "Do it differently")
        #expect(messages[3].text == "Step two.\n\nStep three." && messages[3].tools?.map(\.status) == [.done, .failed])
        #expect(messages[3].tools?.last?.output.contains("No, keep the build") == true)
        #expect(messages[4].text == "No, keep the build" && messages[5].text == "Finished.")
        #expect(messages.allSatisfy { $0.error == nil && $0.stopped == nil })
        // The model saw the message after the first command's result, before its next call.
        #expect(bench.calls.count == 4 && bench.calls[1].suffix(2) == ["tool", "user"])
        #expect(bench.lastSent.contains("No, keep the build"))
    }

    // The changes are those of the whole chat, not of its last turn alone.
    @Test(.enabled(if: binary != nil), .timeLimit(.minutes(2))) func theChangesAreThoseOfEveryTurn() async throws {
        let bench = try Bench([
            ["tool": "write", "args": ["path": "first.txt", "content": "one\n"]], ["text": "Made the first."],
            ["text": "Nothing to change this time."],
            ["tool": "write", "args": ["path": "second.txt", "content": "two\n"]], ["text": "Made the second."],
        ], mode: .auto)
        defer { bench.end() }
        // A git repository, which OpenCode tells the changes of.
        for arguments in [["init", "-q"], ["add", "-A"], ["-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "start"]] {
            let git = Process()
            git.executableURL = URL(filePath: "/usr/bin/git")
            git.arguments = arguments
            git.currentDirectoryURL = bench.project
            try git.run()
            git.waitUntilExit()
        }
        for message in ["Make the first file.", "Explain it.", "Make the second file."] {
            bench.chats.send(message, attachments: [], to: bench.target)
            try await waitFor(bench.chats.streaming == nil, "the reply ends", seconds: 60)
        }
        let conversation = try #require(bench.chats.conversations.first)
        var turns: [String] = []
        for turn in conversation.messages.compactMap(\.turn) where turns.last != turn { turns.append(turn) }
        #expect(turns.count == 3)
        let last = await bench.service.changes(of: conversation.id)
        let all = await bench.service.changes(of: conversation.id, turns: turns)
        print("REAL changes:", last?.map(\.file) ?? [], all?.map(\.file) ?? [])
        #expect(last?.map(\.file) == ["second.txt"])
        #expect(Set(all?.map(\.file) ?? []) == ["first.txt", "second.txt"])
    }

    // Stopped, what the agent never read comes back to be sent again; a question answered no stops the turn.
    @Test(.enabled(if: binary != nil), .timeLimit(.minutes(2))) func stoppingTakesBackWhatWasNeverRead() async throws {
        let bench = try Bench([Self.shell("sleep 20; echo one", say: "Step one."), ["text": "Never."]], mode: .auto)
        defer { bench.end() }
        bench.chats.send("Do the task.", attachments: [], to: bench.target)
        try await waitFor(bench.chats.takesMessages && bench.chats.reply?.message.tools?.isEmpty == false, "the agent works", seconds: 30)
        var back: [ChatStore.Refused] = []
        bench.chats.send("Wait", attachments: [], to: bench.target) { back.append($0) }
        try await Task.sleep(for: .milliseconds(500))
        bench.chats.stop()
        try await waitFor(bench.chats.streaming == nil, "the reply stops", seconds: 30)
        #expect(back.map(\.text) == ["Wait"])
        // The next message is the only one the agent reads.
        bench.chats.send("Hello again", attachments: [], to: bench.target)
        try await waitFor(bench.chats.streaming == nil, "the reply ends", seconds: 60)
        let messages = try #require(bench.chats.conversations.first?.messages)
        print("REAL stop:", messages.map { "\($0.role) \($0.text.debugDescription)" }, bench.calls)
        #expect(messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages[1].stopped == true && messages[3].error == nil)
        #expect(bench.calls.last?.filter { $0 == "user" }.count == 2)
    }

    // The real model, through the real OpenCode: in Accept Edits what only looks runs unasked, its words and
    // commands come in order, and a message sent as it works changes what it says. Runs when
    // `BABY_BLUE_LIVE_MODEL` names the model a Splash server serves on `BABY_BLUE_LIVE_PORT` (8000 by default).
    @Test(.enabled(if: binary != nil && ProcessInfo.processInfo.environment["BABY_BLUE_LIVE_MODEL"] != nil), .timeLimit(.minutes(6)))
    func theRealModelWorksUnaskedAndReadsAMessageSentAsItWorks() async throws {
        let environment = ProcessInfo.processInfo.environment
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-turn-\(UUID().uuidString)")
        let project = folder.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("# Notes\n\nFirst line.\nSecond line.\n".utf8).write(to: project.appending(path: "notes.md"))
        let service = AgentService(folder: folder, log: folder.appending(path: "agent.log"), command: [Self.binary!],
                                   base: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
                                          "SHELL": "/bin/zsh", "USER": NSUserName()])
        defer { service.stop() }
        let chats = ChatStore(folder: folder.appending(path: "Chats"))
        chats.agent = service
        chats.place = { _ in AgentPlace(directory: project, instructions: "") }
        chats.setMode(.edits)
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:\(environment["BABY_BLUE_LIVE_PORT"] ?? "8000")")!,
                                model: environment["BABY_BLUE_LIVE_MODEL"]!, acceptsImages: false, effort: "low", context: 65536)
        chats.send("""
            Run these shell commands one at a time, each as its own tool call, and write one short sentence before each: \
            `ls -la`, then `wc -l notes.md`, then `sleep 8`. Then tell me in one sentence what you found.
            """, attachments: [], to: target)
        var asked: [String] = []
        var sent = false
        let deadline = ContinuousClock.now + .seconds(300)
        while chats.streaming != nil, ContinuousClock.now < deadline {
            if let request = chats.reply?.live.permission {
                asked.append("\(request.action) \(request.resources) \(request.why ?? "")")
                chats.answer(.once)
            }
            if !sent, chats.takesMessages, (chats.reply?.message.tools?.count ?? 0) >= 2 {
                sent = true
                chats.send("One more thing: end your final answer with the word PINEAPPLE.", attachments: [], to: target)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let messages = try #require(chats.conversations.first?.messages)
        for message in messages {
            print("LIVE turn:", message.role, message.text.debugDescription.prefix(400), message.tools?.map { "\($0.at ?? -1):\($0.status):\($0.input.prefix(60))" } ?? [],
                  message.error ?? "")
        }
        print("LIVE asked:", asked, "sent:", sent)
        #expect(asked.isEmpty)
        #expect(sent && messages.map(\.role) == [.user, .assistant, .user, .assistant])
        #expect(messages.last?.text.uppercased().contains("PINEAPPLE") == true)
        #expect(messages.allSatisfy { $0.error == nil })
        let tools = messages.flatMap { $0.tools ?? [] }
        #expect(tools.count >= 3 && tools.allSatisfy { $0.status == .done })
        // Each command stands where the answer's text had come to, never before one made earlier.
        for message in messages {
            let places = (message.tools ?? []).compactMap(\.at)
            #expect(places == places.sorted() && places.allSatisfy { $0 <= message.text.utf16.count })
        }
    }
}
