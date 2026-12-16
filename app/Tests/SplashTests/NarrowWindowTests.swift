// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Splash

/// The Chat in a window squeezed to its least width, at each zoom: the composer stays in its
/// column. At 130% its controls took more than the 435 points beside the sidebar, and it drew over
/// the sidebar and past the window's edge, Send out of sight; beside a code chat's changes it did
/// at actual size too. One of the Chat screen's tests, which run one at a time: it lays out many
/// windows, which would hold up the tests that time what the app does as they all start.
extension ChatScreenTests {
    @Test func theComposerStaysInItsColumnInANarrowWindow() async throws {
        let fake = try FakeRuntime("babyblue-narrow", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let model = "owner/A-Model-With-A-Rather-Long-Name-35B"
        try fake.install(model)
        // The server says how much context the model has, for the ring.
        FileManager.default.createFile(atPath: fake.root.appending(path: "context").path, contents: nil)
        let repo = fake.root.appending(path: "a-folder-with-a-long-name", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repo.appending(path: ".git"), withIntermediateDirectories: true)
        let state = fake.state()
        defer { state.quit() }
        let script = try #require(Bundle.module.url(forResource: "opencode_server", withExtension: "py", subdirectory: "Fakes"))
        let service = AgentService(folder: fake.root, log: fake.root.appending(path: "agent.log"),
                                   command: [OpenCodeAgentTests.python, script.path(percentEncoded: false)], base: ["PATH": "/usr/bin:/bin"])
        defer { service.stop() }
        state.agent = service
        await state.launch()
        state.server.start(model, settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        state.draft.text = "Hello"
        #expect(state.showsContext && state.server.reasoning?.thinks == true && !state.installed.isEmpty)
        // The mode with the shortest name and the one with the longest; each of them where pictured.
        for mode in Snapshot.directory == nil ? [ChatMode.chat, .edits] : ChatMode.allCases {
            state.chats.setMode(mode)
            await checkWidths(state, "a new chat, \(mode)")
        }
        // At its least, the composer says what the model may do, and can be sent.
        #expect(Set(ChatMode.allCases.map(\.shortTitle)).count == ChatMode.allCases.count)

        state.openProject(state.projects.create(name: "My App", folder: repo).id)
        state.chats.setMode(.auto)
        state.draft.text = "Add a second line to notes.md"
        state.sendDraft()
        try await waitFor(state.chats.streaming == nil && state.chats.current != nil, "the reply ends", seconds: 20)
        #expect(state.chats.current?.mode == .auto)
        state.draft.text = "And a third"
        await checkWidths(state, "a code chat")

        guard Snapshot.directory != nil else { return }
        defer { state.actualSize() }
        for zoom in [1, 1.3, 2] {
            state.zoom = zoom
            for width in [800.0, 900, 1000, 1120, 1300] {
                await Snapshot.save("narrow-code-\(zoom)-\(Int(width))", size: CGSize(width: width, height: 640), MainView().environment(state))
            }
        }
        state.newChat()
        for zoom in [1, 1.3, 2] {
            state.zoom = zoom
            for width in [800.0, 900, 1000, 1120] {
                await Snapshot.save("narrow-new-\(zoom)-\(Int(width))", size: CGSize(width: width, height: 640), MainView().environment(state))
            }
        }
        state.zoom = 1.3
        await Snapshot.save("narrow-changes-open", size: CGSize(width: 800, height: 700),
                            VStack(spacing: 0) {
                                ChangesBar(conversation: try! #require(state.chats.conversations.first), open: .constant(true))
                                Spacer()
                            }.font(Zoom.body).environment(state))
    }

    /// How far past its least width the window is laid out, and back at it.
    private static let past: [CGFloat] = [0, 40, 120, 250, 400, 700, 0]

    /// Lays the window out from its least width up (`past`), and expects the composer's text
    /// between the sidebar and the window's edge, as far from each: at actual size, at 130% and at
    /// the largest, or at every zoom where pictured. Each zoom at once, without a wait, and back to
    /// actual size before other tests go on between two: the zoom is the whole app's, their
    /// windows' too, which all draw again as it changes.
    private func checkWidths(_ state: AppState, _ what: String) async {
        for zoom in Snapshot.directory == nil ? [1, 1.3, 2] : Zoom.steps {
            try? await Task.sleep(for: .milliseconds(10))
            state.zoom = zoom
            defer { state.actualSize() }
            let least = leastWindowWidth
            #expect(least < 900)
            let window = NSWindow(contentViewController: NSHostingController(rootView: ChatScreen().font(Zoom.body).environment(state)))
            for width in Self.past.map({ least + $0 }) {
                window.setContentSize(CGSize(width: width, height: 640))
                for _ in 0..<3 { window.contentView?.layoutSubtreeIfNeeded() }
                guard let view = window.contentView, let field = Self.field(in: view) else {
                    Issue.record("no composer")
                    return
                }
                let text = field.convert(field.bounds, to: nil)
                let code = state.chats.current?.mode?.isCode == true
                let side = sidebarWidth + 1
                let panel = code && width - side >= Composer.leastColumn + 1 + Zoom.width(320) ? Zoom.width(320) + 1 : 0
                let column = side...(width - panel)
                let before = text.minX - column.lowerBound, after = column.upperBound - text.maxX
                #expect(before >= Composer.leastMargin + 16 - 0.5 && abs(before - after) <= 1,
                        "\(what) at \(zoom), \(width) wide: \(before) before the text, \(after) after it")
            }
        }
    }

    /// The composer's text, scrolled in its view.
    private static func field(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let text = scroll.documentView as? NSTextView, !text.isFieldEditor { return scroll }
        return view.subviews.lazy.compactMap(field).first
    }
}
