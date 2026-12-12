// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import Foundation
import Testing

@testable import Splash

/// The line under an agent's reply while it works: what Splash's status says of the turn, and
/// the words the line makes of it.
@MainActor
struct WorkingLineTests {
    let asked = Date(timeIntervalSince1970: 1_000)

    /// A status as Splash 1.7.8 gives it, with `requests` running and `written` tokens written since it started.
    func status(written: Int, _ requests: [[String: Any]] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["metrics": ["decode_output_tokens": written, "decode_tokens_per_second": 211.5],
                                                    "active_requests": requests])
    }

    @Test func theStatusSaysWhatTheTurnsRequestDoes() throws {
        // Reading its prompt: so many tokens of so many (as recorded from Splash).
        let reading = try status(written: 500, [["id": 1, "phase": "prefill", "priority": "normal", "prompt_tokens": 25_923,
                                                  "prompt_processed": 12_288, "generated_tokens": 0]])
        #expect(AgentWork.written(in: reading) == 500)
        #expect(AgentWork.reported(reading, base: 400, last: nil, elapsed: 0)
            == AgentWork(stage: .reading(12_288, of: 25_923), tokens: 100))
        // Writing: its speed, from what it wrote since it last said.
        let writing = try status(written: 728, [["id": 1, "phase": "decode", "priority": "normal", "generated_tokens": 228]])
        let first = try #require(AgentWork.reported(writing, base: 400, last: nil, elapsed: 0))
        #expect(first == AgentWork(stage: .writing, tokens: 328))
        let later = try status(written: 956, [["id": 1, "phase": "decode", "priority": "normal"]])
        #expect(AgentWork.reported(later, base: 400, last: first, elapsed: 1) == AgentWork(stage: .writing, tokens: 556, speed: 228))
        // Waiting, queued or for memory.
        let queued = try status(written: 400, [["id": 2, "phase": "queued", "priority": "normal"]])
        #expect(AgentWork.reported(queued, base: 400, last: nil, elapsed: 0)?.stage == .waiting("Queued"))
        let memory = try status(written: 400, [["id": 2, "phase": "waiting_resources", "priority": "normal"]])
        #expect(AgentWork.reported(memory, base: 400, last: nil, elapsed: 0)?.stage == .waiting("Waiting for memory"))
        // A title's request, in the background, is not the turn's; a server started again counts from nothing.
        let title = try status(written: 50, [["id": 3, "phase": "decode", "priority": "background"]])
        #expect(AgentWork.reported(title, base: 400, last: nil, elapsed: 0) == AgentWork(stage: .idle, tokens: 0))
        // Not a status.
        #expect(AgentWork.reported(Data("<html>".utf8), base: 0, last: nil, elapsed: 0) == nil)
    }

    @Test func theWorkingLineSaysWhatTheAgentDoes() {
        let reply = ChatMessage(role: .assistant, text: "")
        func line(_ work: AgentWork?, for message: ChatMessage = ChatMessage(role: .assistant, text: ""),
                  latest: ChatStore.Live.Streamed? = nil, asleep: Bool = false, agent: Bool = true) -> ReplyLine? {
            var live = ChatStore.Live(asked: asked)
            live.agent = agent
            live.work = work
            live.latest = latest
            return ReplyLine(working: message, live: live, asleep: asleep)
        }
        // Before the server says: working, the seconds the page counts.
        #expect(line(nil) == ReplyLine(verb: "Working", facts: nil, since: asked))
        #expect(line(nil, asleep: true) == ReplyLine(verb: "Loading into memory", facts: nil, since: asked))
        // Reading, how far.
        #expect(line(AgentWork(stage: .reading(12_288, of: 25_923), tokens: 300))
            == ReplyLine(verb: "Reading", facts: "12K of 26K tokens", since: asked))
        // Thinking or writing, as it streamed last: the tokens of the turn and how fast.
        #expect(line(AgentWork(stage: .writing, tokens: 1_234, speed: 228.4))
            == ReplyLine(verb: "Thinking", facts: "1.2K tokens · 228 tok/s", since: asked))
        #expect(line(AgentWork(stage: .writing, tokens: 80), latest: .writing)
            == ReplyLine(verb: "Writing", facts: "80 tokens", since: asked))
        #expect(line(AgentWork(stage: .waiting("Queued"), tokens: 0)) == ReplyLine(verb: "Queued", facts: nil, since: asked))
        // A tool call the model writes yet, then the tool as it runs.
        var editing = reply
        editing.tools = [ToolCall(id: "1", name: "edit")]
        #expect(line(AgentWork(stage: .writing, tokens: 900, speed: 200), for: editing)?.verb == "Writing the change")
        editing.tools = [ToolCall(id: "1", name: "edit", input: "{}")]
        #expect(line(AgentWork(stage: .idle, tokens: 900), for: editing)
            == ReplyLine(verb: "Editing a file", facts: "900 tokens", since: asked))
        var searching = reply
        searching.tools = [ToolCall(id: "1", name: "read", input: "{}", status: .done), ToolCall(id: "2", name: "notes_search", input: "{}")]
        #expect(line(AgentWork(stage: .idle, tokens: 0), for: searching)?.verb == "Using notes_search")
        // Nothing while a question waits on the user, for a reply not the agent's, or once it ends.
        var asking = ChatStore.Live(asked: asked)
        asking.agent = true
        asking.permission = PermissionRequest(id: "p", session: "s", action: "shell", resources: ["ls"], patch: nil)
        #expect(ReplyLine(working: reply, live: asking, asleep: false) == nil)
        #expect(line(nil, agent: false) == nil)
        #expect(ReplyLine(working: reply, live: nil, asleep: false) == nil)
    }

    @Test func overAnAgentsReplyTheLineIsItsThinkingAlone() {
        let started = asked + 2
        var live = ChatStore.Live(asked: asked, thinking: started)
        live.agent = true
        // No Reading over it, which the line under it says.
        #expect(ReplyLine(ChatMessage(role: .assistant, text: ""), live: live, asleep: false) == nil)
        // Thinking, without the seconds, which the line under it counts.
        #expect(ReplyLine(ChatMessage(role: .assistant, text: "", reasoning: "Hm."), live: live, asleep: false)
            == ReplyLine(verb: "Thinking", facts: nil, since: nil))
    }
}
