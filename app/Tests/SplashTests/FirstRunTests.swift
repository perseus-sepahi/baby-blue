// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// The first run: a Mac with too little memory stopped, the default model first and with Text only,
/// and the welcome on the app's first launch alone.
@MainActor
struct FirstRunTests {
    @Test func aMacWithLessThan48GBIsStoppedAndToldWhy() async throws {
        let fake = try FakeRuntime("babyblue-memory", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        state.memory = 32
        await state.launch()
        #expect(state.blocker?.title == "This Mac Can’t Run \(Brand.name)")
        #expect(state.blocker?.message.contains("48 GB") == true && state.blocker?.message.contains("32 GB") == true)
    }

    @Test func theDefaultModelComesFirstWithItsVision() async throws {
        let fake = try FakeRuntime("babyblue-default", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        #expect(state.catalog.suggestions(memory: 64).first?.id == Brand.defaultModel.id)
        #expect(state.catalog.suggestions(memory: 36).allSatisfy { $0.id != Brand.defaultModel.id })
        // Its vision projector is one the runtime takes: nothing turns Text only on for it.
        #expect(Brand.defaultModel.about.contains("sees images"))
        #expect(state.options["--language-only"] == nil)
    }

    @Test func theWelcomeShowsOnTheAppsFirstLaunchAlone() async throws {
        let fake = try FakeRuntime("babyblue-welcome", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        await state.launch()
        #expect(!state.showsWelcome)
        state.quit()
        let first = fake.state()
        first.offersWelcome = true
        await first.launch()
        #expect(first.showsWelcome)
        first.defaults.set(true, forKey: AppState.welcomedKey)
        first.quit()
        let next = fake.state()
        next.offersWelcome = true
        await next.launch()
        #expect(!next.showsWelcome)
        next.quit()
    }
}

@MainActor
struct WelcomeScreenTests {
    @Test func theWelcomePictured() async throws {
        guard Snapshot.directory != nil else { return }
        let fake = try FakeRuntime("babyblue-welcome-picture", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        await state.launch()
        await Snapshot.save("welcome", size: CGSize(width: 560, height: 470), Welcome().environment(state))
    }
}
