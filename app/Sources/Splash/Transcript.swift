// Modified by the Baby Blue fork of Inco AI's Splash (Apache-2.0): tool calls, permission questions, what the agent does as it works, the messages sent as it works and the reply read aloud go to the page.
import SwiftUI
import WebKit

/// The open conversation, shown as a page of the app's (`WebPage`, Transcript/transcript.html):
/// only data goes to it, as JSON: the whole conversation when it changes, and while a reply
/// streams, that reply alone. The page outlives the Chat it shows in, so that showing the Chat
/// again, or another conversation, never loads it again. The user's images it loads from the app
/// (`ChatImages`).
@MainActor
final class Transcript {
    /// What Ask Again asks of the app.
    var askAgain: () -> Void = {}
    /// The answer to the agent's question (Baby Blue).
    var answer: (AgentClient.Decision) -> Void = { _ in }
    /// A reply's speaker button: read it aloud, or stop (Baby Blue).
    var speak: (UUID) -> Void = { _ in }
    /// The pointer came over a speaker button: the voice loads, to start at once (Baby Blue).
    var warmVoice: () -> Void = {}
    /// The reply being read aloud, and whether nothing of it is heard yet, which the page marks
    /// (Baby Blue).
    private var speaking = Speaking(id: nil, preparing: false)

    struct Speaking: Encodable, Equatable {
        let id: UUID?
        let preparing: Bool
    }

    let page: WebPage
    private let images: ChatImages
    /// What the page shows, or will once it has loaded: the conversation as kept, and the reply
    /// that streams in it, in place of its last message.
    private var shown: TranscriptPage?
    private var reply: TranscriptMessage?

    /// A transcript of conversations whose attachments are kept in `attachments`.
    init(runtime: Runtime, attachments: URL) {
        images = ChatImages(folder: attachments)
        page = WebPage("transcript", in: "Transcript", runtime: runtime,
                       glyphs: ["again": Glyph("arrow.clockwise", size: 12), "document": Glyph("doc.text", size: 20, weight: .light),
                                "speak": Glyph("speaker.wave.2", size: 12), "speaking": Glyph("stop.circle", size: 12)],
                       schemes: [ChatImages.scheme: images])
        page.receive = { [weak self] message in
            if message["askAgain"] != nil { self?.askAgain() }
            if let decision = (message["permission"] as? String).flatMap(AgentClient.Decision.init(rawValue:)) {
                self?.answer(decision)
            }
            if let id = (message["speak"] as? String).flatMap(UUID.init(uuidString:)) { self?.speak(id) }
            if message["warmVoice"] != nil { self?.warmVoice() }
        }
        page.didLoad = { [weak self] in
            guard let self, let shown else { return }
            page.call("transcript.show(JSON.parse(json))", with: shown.streaming(reply))
            page.call("transcript.speaking(JSON.parse(json))", with: speaking)
        }
    }

    /// Marks `id` as the reply being read aloud, none for nil, `preparing` while nothing of it is
    /// heard yet (Baby Blue).
    func showSpeaking(_ id: UUID?, preparing: Bool = false) {
        let now = Speaking(id: id, preparing: id != nil && preparing)
        guard now != speaking else { return }
        speaking = now
        page.call("transcript.speaking(JSON.parse(json))", with: now)
    }

    /// Shows `conversation` and `reply`, the reply that streams in it where it is its last
    /// message: the reply alone while only it changed, as each flush of it does, which the
    /// conversation, the same, tells at once; the whole conversation otherwise, but its last
    /// message alone where only that changed, as a reply that ended; nothing when the page shows
    /// them already.
    func show(_ conversation: TranscriptPage, reply: TranscriptMessage?) {
        let reply = reply.flatMap { conversation.messages.last?.id == $0.id ? $0 : nil }
        defer { (shown, self.reply) = (conversation, reply) }
        if conversation == shown {
            guard reply != self.reply, let last = reply ?? conversation.messages.last else { return }
            return page.call("transcript.update(JSON.parse(json))", with: last)
        }
        images.images = Dictionary(conversation.messages.compactMap { $0.images.isEmpty ? nil : ($0.id, $0.images) }) { _, last in last }
        switch Self.change(from: shown?.streaming(self.reply), to: conversation.streaming(reply)) {
        case .none: break
        case .message(let message): page.call("transcript.update(JSON.parse(json))", with: message)
        case .page(let conversation): page.call("transcript.show(JSON.parse(json))", with: conversation)
        }
    }

    enum Change: Equatable {
        case none
        /// The last message alone, as a reply that ended.
        case message(TranscriptMessage)
        case page(TranscriptPage)
    }

    /// What the page needs to be sent to go from `shown` to `page`.
    static func change(from shown: TranscriptPage?, to page: TranscriptPage) -> Change {
        guard let shown, shown.id == page.id, shown.askAgain == page.askAgain,
              shown.messages.count == page.messages.count, let last = page.messages.last,
              shown.messages.last?.id == last.id, shown.messages.dropLast() == page.messages.dropLast()
        else { return .page(page) }
        return shown.messages.last == last ? .none : .message(last)
    }
}

/// The transcript in the Chat's layout: a view of its own that takes the transcript's one web view
/// in, so that the page outlives the Chat.
struct TranscriptView: NSViewRepresentable {
    let transcript: Transcript
    let page: TranscriptPage
    /// The reply that streams in it.
    var reply: TranscriptMessage?

    func makeNSView(context: Context) -> NSView {
        transcript.page.container()
    }

    func updateNSView(_ container: NSView, context: Context) {
        transcript.show(page, reply: reply)
    }
}

/// A conversation as the transcript's page shows it.
struct TranscriptPage: Encodable, Equatable {
    /// Ask Again, which the last reply has: whether it can ask now, and what it says.
    struct AskAgain: Encodable, Equatable {
        let enabled: Bool
        let help: String
    }

    let id: UUID
    private(set) var messages: [TranscriptMessage]
    let askAgain: AskAgain

    /// `conversation` as kept, its models named by `name`.
    init(_ conversation: Conversation, askAgain: AskAgain, name: (String) -> String) {
        id = conversation.id
        messages = conversation.messages.map { TranscriptMessage($0, live: nil, asleep: false, name: name) }
        self.askAgain = askAgain
    }

    /// The page with `reply`, the reply that streams, in place of its last message.
    func streaming(_ reply: TranscriptMessage?) -> TranscriptPage {
        guard let reply, messages.last?.id == reply.id else { return self }
        var page = self
        page.messages[page.messages.count - 1] = reply
        return page
    }
}

/// A message as the page shows it.
struct TranscriptMessage: Encodable, Equatable {
    let id: UUID
    let role: ChatMessage.Role
    let text: String
    let reasoning: String
    /// The user's images, sent as the addresses the page loads them from (`ChatImages`).
    let images: [Attachment]
    /// The user's PDFs, as their chips show them.
    let documents: [Document]

    struct Document: Encodable, Equatable {
        let name: String
        /// Its pages and size, as its chip shows them.
        let details: String
    }
    let error: String?
    /// The line over a reply, if it has one.
    let line: ReplyLine?
    /// The line under an agent's reply while it works (Baby Blue).
    let work: ReplyLine?
    /// Whether the reply streams.
    let live: Bool
    /// The model that answered, how fast, and whether it was stopped.
    let details: String
    /// The agent's tool calls, and what it asks before one acts (Baby Blue).
    let tools: [ToolCall]
    let permission: Permission?

    struct Permission: Encodable, Equatable {
        let id: String
        let title: String
        let detail: String
        let patch: String?
        /// What the answer that lasts is called: "Always Allow", or "Always Allow Here" of a folder.
        let always: String
        /// What that answer covers, where it needs saying.
        let note: String?
    }

    /// The messages sent as the agent works on the reply, each until it reads it (Baby Blue).
    let queued: [Queued]

    struct Queued: Encodable, Equatable {
        let id: UUID
        let text: String
        /// What is said under it: that the agent has yet to read it, and what it carries.
        let note: String

        init(_ message: ChatMessage, asked: Bool) {
            id = message.id
            text = message.text
            let attached = message.attachments?.count ?? 0
            let carries = attached == 0 ? nil : attached == 1 ? "1 attachment" : "\(attached) attachments"
            note = ([asked ? "Sent as the answer" : "Sent · read before its next step"] + [carries].compactMap { $0 }).joined(separator: " · ")
        }
    }

    init(_ message: ChatMessage, live: ChatStore.Live?, asleep: Bool, name: (String) -> String) {
        id = message.id
        role = message.role
        text = message.text
        reasoning = message.reasoning
        images = (message.attachments ?? []).filter { $0.kind == .image }
        documents = (message.attachments ?? []).filter { $0.kind != .image }.map { Document(name: $0.name ?? "PDF", details: $0.details) }
        error = message.error
        line = message.role == .assistant ? ReplyLine(message, live: live, asleep: asleep) : nil
        work = message.role == .assistant ? ReplyLine(working: message, live: live, asleep: asleep) : nil
        self.live = live != nil
        tools = message.tools ?? []
        permission = live?.permission.map(Permission.init)
        queued = (live?.queued ?? []).map { Queued($0, asked: false) }
        details = [message.model.map(name), message.tokensPerSecond.map { "\(Format.whole($0)) tok/s" },
                   message.stopped == true ? "Stopped" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private enum CodingKeys: CodingKey {
        case id, role, text, reasoning, images, documents, error, line, work, live, details, tools, permission, queued
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encode(reasoning, forKey: .reasoning)
        try container.encode(images.indices.map { ChatImages.url(message: id, index: $0) }, forKey: .images)
        try container.encode(documents, forKey: .documents)
        try container.encode(error, forKey: .error)
        try container.encode(line, forKey: .line)
        try container.encode(work, forKey: .work)
        try container.encode(live, forKey: .live)
        try container.encode(details, forKey: .details)
        try container.encode(tools, forKey: .tools)
        try container.encode(permission, forKey: .permission)
        try container.encode(queued, forKey: .queued)
    }
}

/// The line over a reply, of what comes before its answer: Loading into memory while a model the
/// idle release put to sleep loads again, Reading while the prompt is read, then Thinking while the
/// model thinks, and once it answers, what the thinking took. While it waits, the page counts the
/// seconds since `since` itself, once a second, from the first.
struct ReplyLine: Encodable, Equatable {
    let verb: String
    /// Its figures, in a fainter tone.
    let facts: String?
    let since: Date?

    // Every key, null for none, as the page reads them.
    private enum CodingKeys: CodingKey {
        case verb, facts, since
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(verb, forKey: .verb)
        try container.encode(facts, forKey: .facts)
        try container.encode(since, forKey: .since)
    }
}

extension ReplyLine {
    /// The line over `message`, streaming while `live` is given; nil for a reply that neither
    /// waits for its answer nor thought.
    init?(_ message: ChatMessage, live: ChatStore.Live?, asleep: Bool) {
        // Once the answer comes, the line says what the thinking took.
        let waiting = message.text.isEmpty ? live : nil
        // An agent's reply says what it does under it (`init(working:)`): over it, its thinking alone.
        if live?.agent == true, message.reasoning.isEmpty { return nil }
        if let live = waiting, message.reasoning.isEmpty {
            // After the idle release, the model loads again before it reads.
            verb = asleep ? "Loading into memory" : "Reading"
            facts = asleep ? nil : live.read.map { "\(Int($0 * 100))%" }
            since = facts == nil ? live.asked : nil
        } else if let started = waiting?.thinking {
            verb = "Thinking"
            facts = nil
            since = waiting?.agent == true ? nil : started
        } else if !message.reasoning.isEmpty {
            verb = "Thinking"
            let facts = [message.reasoningTokens.map { "\(Format.count($0)) tokens" }, message.thinkingTime.map(Format.seconds)]
                .compactMap { $0 }.joined(separator: " · ")
            self.facts = facts.isEmpty ? nil : facts
            since = nil
        } else {
            return nil
        }
    }
}

extension ReplyLine {
    /// The line under an agent's reply while its turn runs (Baby Blue), so that a turn that shows
    /// nothing new for a while still shows it works: what it does now, as the model's server and
    /// the agent say, the tokens the model has written in the turn and how fast it writes now, and
    /// the seconds since it was asked, which the page counts. Nil for a reply that doesn't stream,
    /// or while a question waits on the user, whose card asks instead.
    init?(working message: ChatMessage, live: ChatStore.Live?, asleep: Bool) {
        guard let live, live.agent, live.permission == nil else { return nil }
        let tool = message.tools?.last { $0.status == .running }
        let work = live.work
        switch work?.stage {
        case .waiting(let why)?:
            verb = why
        case .reading?:
            verb = "Reading"
        case .writing?:
            // A tool call the model writes yet, as an edit's change.
            if let tool, tool.input.isEmpty { verb = Self.preparing(tool.name) }
            else { verb = live.latest == .writing ? "Writing" : "Thinking" }
        case .idle?, nil:
            if let tool, !tool.input.isEmpty { verb = Self.running(tool.name) }
            else if let tool { verb = Self.preparing(tool.name) }
            else { verb = asleep ? "Loading into memory" : "Working" }
        }
        // While it reads, how far; else the tokens written in the turn, and while it writes, how fast.
        var figures: [String] = []
        if case .reading(let read, let total)? = work?.stage {
            if total > 0 { figures.append("\(Format.count(read)) of \(Format.count(total)) tokens") }
        } else if let work, work.tokens > 0 {
            figures.append("\(Format.count(work.tokens)) tokens")
        }
        if let speed = work?.speed, work?.stage == .writing { figures.append("\(Format.whole(speed)) tok/s") }
        facts = figures.isEmpty ? nil : figures.joined(separator: " · ")
        since = live.asked
    }

    /// What the agent does as `tool`, as OpenCode names it, runs.
    static func running(_ tool: String) -> String {
        switch tool {
        case "read": "Reading a file"
        case "glob", "list": "Listing files"
        case "grep": "Searching files"
        case "webfetch": "Reading a web page"
        case "websearch": "Searching the web"
        case "edit": "Editing a file"
        case "write": "Writing a file"
        case "shell": "Running a command"
        case "skill": "Using a skill"
        case "question": "Asking"
        default: "Using \(tool)"
        }
    }

    /// What the model does as it writes a call of `tool`.
    static func preparing(_ tool: String) -> String {
        switch tool {
        case "edit", "write": "Writing the change"
        case "shell": "Writing a command"
        default: "Preparing a tool call"
        }
    }
}

/// The user's images in the Chat, which the page loads as chat-image://MESSAGE/INDEX: those of the
/// conversation it shows, read from their files as they show, so that the data sent to the page
/// holds no image, nor its comparisons of a message as last drawn.
@MainActor
final class ChatImages: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "chat-image"

    /// Where the attachments are kept.
    let folder: URL
    /// The images of the conversation shown, by message.
    var images: [UUID: [Attachment]] = [:]

    init(folder: URL) {
        self.folder = folder
    }

    /// Where the page loads the image at `index` of `message`.
    nonisolated static func url(message: UUID, index: Int) -> String {
        "\(scheme)://\(message.uuidString)/\(index)"
    }

    /// The image `url` names, if it names one of the conversation shown, and its data.
    func image(_ url: URL) -> (attachment: Attachment, data: Data)? {
        guard url.scheme == Self.scheme, let message = url.host().flatMap(UUID.init(uuidString:)),
              let index = Int(url.lastPathComponent), let images = images[message], images.indices.contains(index),
              let data = try? Data(contentsOf: folder.appending(path: images[index].file))
        else { return nil }
        return (images[index], data)
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let image = image(url) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        task.didReceive(URLResponse(url: url, mimeType: image.attachment.type, expectedContentLength: image.data.count,
                                    textEncodingName: nil))
        task.didReceive(image.data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}
