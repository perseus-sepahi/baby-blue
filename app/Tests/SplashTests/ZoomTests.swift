// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import Testing

@testable import Splash

/// Zoom: its steps and keys, kept between launches, and the conversation drawn larger.
@MainActor
struct ZoomTests {
    static func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0)!
    }

    @Test func itsKeysAndSteps() {
        #expect(Zoom.change(for: Self.key("=", .command)) == 1)
        #expect(Zoom.change(for: Self.key("+", [.command, .shift])) == 1)
        #expect(Zoom.change(for: Self.key("-", .command)) == -1)
        #expect(Zoom.change(for: Self.key("0", .command)) == 0)
        #expect(Zoom.change(for: Self.key("=", [])) == nil)
        #expect(Zoom.change(for: Self.key("-", [.command, .option])) == nil)
        #expect(Zoom.change(for: Self.key("a", .command)) == nil)
        #expect(Zoom.larger(than: 1) == 1.15 && Zoom.larger(than: 2) == 2)
        #expect(Zoom.smaller(than: 1) == 0.85 && Zoom.smaller(than: 0.75) == 0.75)
    }

    @Test func theZoomIsKeptAndDrawsTheConversationLarger() async throws {
        let fake = try FakeRuntime("babyblue-zoom", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        await state.launch()
        #expect(state.zoom == 1)
        // 115%, 130%, 150%.
        state.zoomIn()
        state.zoomIn()
        state.zoomIn()
        #expect(state.zoom == 1.5)
        #expect(state.transcript.page.zoom == 1.5)
        // The next launch has it.
        #expect(Zoom.kept(state.defaults) == 1.5)
        if Snapshot.directory != nil {
            state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
            try await waitFor(state.server.phase == .ready, "ready")
            state.section = .chat
            let target = ChatTarget(url: state.server.settings.url, model: "example/Model", acceptsImages: false, effort: "")
            state.chats.send("How large is this text now?", attachments: [], to: target)
            try await waitFor(state.chats.streaming == nil, "the reply ends")
            await Snapshot.save("zoom-150", MainView().environment(state))
        }
        state.actualSize()
        #expect(state.zoom == 1 && Zoom.kept(state.defaults) == 1)
    }
}
