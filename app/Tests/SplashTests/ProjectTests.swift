// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// Projects: kept and read again, General always there, deleted with care for the user's folder,
/// and a chat's agent working in its project's folder with its instructions.
@MainActor
struct ProjectTests {
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "projects-\(UUID().uuidString)")
    }

    @Test func projectsAreKeptAndGeneralIsAlwaysFirst() throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults.kept(in: folder)
        let store = ProjectStore(folder: folder, defaults: defaults)
        #expect(store.projects.map(\.name) == ["General"])
        let mine = FileManager.default.temporaryDirectory.appending(path: "mine-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mine) }
        let thesis = store.create(name: "  Thesis  ", instructions: "Answer as my advisor.", folder: mine)
        store.create(name: "Apple Pie")
        #expect(store.projects.map(\.name) == ["General", "Apple Pie", "Thesis"])
        #expect(store.open != thesis.id)
        store.open = thesis.id
        var edited = thesis
        edited.instructions = "Be brief."
        store.update(edited)
        let again = ProjectStore(folder: folder, defaults: defaults)
        #expect(again.projects.map(\.name) == ["General", "Apple Pie", "Thesis"])
        #expect(again.open == thesis.id)
        #expect(again.current.instructions == "Be brief.")
        // A folder of the user's is where its chats work; deleting the project leaves it.
        #expect(again.place(of: thesis.id).directory.standardizedFileURL == mine.standardizedFileURL)
        again.delete(thesis.id)
        #expect(FileManager.default.fileExists(atPath: mine.path))
        #expect(again.open == Project.generalID)
        #expect(ProjectStore(folder: folder, defaults: defaults).projects.map(\.name) == ["General", "Apple Pie"])
        // General can't be deleted, and its folder is the one chats used before projects.
        again.delete(Project.generalID)
        #expect(again.projects.first?.isGeneral == true)
        #expect(again.place(of: nil).directory.lastPathComponent == "General")
    }

    // Saved, the editor changes what it edits and nothing else: what was added as it showed stays.
    @Test func theEditorSavesOntoTheProjectAsItIsNow() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "projects-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProjectStore(folder: folder, defaults: UserDefaults.kept(in: folder))
        let project = store.create(name: "Pie")
        // As the editor shows: a skill turned on, a connector used.
        let connector = UUID()
        store.setSkill("haiku-writer", true, in: project.id)
        store.setConnector(connector, true, in: project.id)
        #expect(!store.edit(project.id, name: "Apple Pie", instructions: "Be brief.", folder: nil))
        let saved = store.project(project.id)
        #expect(saved.name == "Apple Pie" && saved.instructions == "Be brief.")
        #expect(saved.skills == ["haiku-writer"] && saved.connectors == [connector])
        // A folder chosen says so, for the project's chats to begin again there.
        #expect(store.edit(project.id, name: "Apple Pie", instructions: "Be brief.", folder: "/tmp/pie"))
        #expect(store.place(of: project.id).own == false && store.place(of: nil).own)
    }

    @Test func aNewChatJoinsTheOpenProject() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let projects = ProjectStore(folder: folder.appending(path: "Projects"), defaults: UserDefaults.kept(in: folder))
        let project = projects.create(name: "Trip", instructions: "I am planning a trip to Kyoto.")
        let chats = ChatStore(folder: folder.appending(path: "Chats"))
        chats.agent = service
        chats.openProject = { projects.open == Project.generalID ? nil : projects.open }
        chats.place = { projects.place(of: $0.project) }
        chats.send("Where should I stay?", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        #expect(chats.conversations.first?.project == project.id)
        let requests = OpenCodeAgentTests.requests(in: folder)
        let created = try #require(requests.first { $0["path"] as? String == "/api/session" }?["body"] as? [String: Any])
        #expect((created["location"] as? [String: Any])?["directory"] as? String
            == projects.keptFolder(of: project).path(percentEncoded: false))
        let prompt = try #require(requests.first { ($0["path"] as? String)?.hasSuffix("/prompt") == true }?["body"] as? [String: Any])
        let text = try #require(prompt["text"] as? String)
        #expect(text.hasPrefix("Instructions for this project, from the user:\n\nI am planning a trip to Kyoto."))
        #expect(text.hasSuffix("Where should I stay?"))
        // Back in General, a new chat is General's.
        projects.open = Project.generalID
        chats.newChat()
        chats.send("Hello", attachments: [], to: OpenCodeAgentTests.target)
        try await waitFor(chats.streaming == nil, "the reply ends", seconds: 20)
        #expect(chats.conversations.first?.project == nil)
    }
}

/// The Chat with projects, pictured where `SPLASH_APP_SNAPSHOTS` names a folder: the switcher over
/// the open project's chats, and the project editor.
@MainActor
struct ProjectScreenTests {
    @Test func theSidebarShowsTheOpenProjectsChats() async throws {
        let fake = try FakeRuntime("babyblue-projects", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        await state.launch()
        state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        let target = try #require(state.chats.agent == nil ? nil : ChatTarget(url: state.server.settings.url, model: "example/Model",
                                                                              acceptsImages: false, effort: ""))
        state.chats.send("A quick question", attachments: [], to: target)
        try await waitFor(state.chats.streaming == nil, "the reply ends")
        let project = state.projects.create(name: "Kyoto Trip", instructions: "I am planning two weeks in Kyoto in April. Keep answers practical.")
        state.openProject(project.id)
        state.chats.send("Where should we stay?", attachments: [], to: target)
        try await waitFor(state.chats.streaming == nil, "the reply ends")
        #expect(state.chats(in: project.id).count == 1)
        #expect(state.chats(in: Project.generalID).count == 1)
        await Snapshot.save("projects-chat", MainView().environment(state))
        await Snapshot.save("projects-editor", size: CGSize(width: 480, height: 520),
                            ProjectEditor(editing: .edit(state.projects.current)).environment(state))
        // Opening General shows its chat alone, and a chat of the other project gives way to a new one.
        state.openProject(Project.generalID)
        #expect(state.chats.current == nil)
    }
}

/// Choosing a folder to work in: a project of its own, made once and opened again, and a new chat
/// in it that asks before it changes anything.
@MainActor
struct FolderChoiceTests {
    @Test func aFolderChosenIsAProjectOfItsOwn() async throws {
        let fake = try FakeRuntime("babyblue-folder", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let folder = fake.root.appending(path: "thesis-code", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = fake.state()
        defer { state.quit() }
        await state.launch()
        #expect(state.chats.mode == .chat)
        state.workIn(folder)
        let project = state.projects.current
        #expect(project.name == "thesis-code")
        #expect(project.folder.map { URL(filePath: $0).standardizedFileURL } == folder.standardizedFileURL)
        #expect(state.chats.mode == .ask)
        #expect(state.projects.place(of: project.id).directory.standardizedFileURL == folder.standardizedFileURL)
        // Back to General, then the same folder again: the same project, not a second one.
        state.openProject(Project.generalID)
        state.workIn(folder.appending(path: "."))
        #expect(state.projects.open == project.id)
        #expect(state.projects.projects.filter { $0.folder != nil }.count == 1)
        if Snapshot.directory != nil {
            let script = try #require(Bundle.module.url(forResource: "opencode_server", withExtension: "py", subdirectory: "Fakes"))
            state.agent = AgentService(folder: fake.root, log: fake.root.appending(path: "agent.log"),
                                       command: [OpenCodeAgentTests.python, script.path(percentEncoded: false)])
            state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
            try await waitFor(state.server.phase == .ready, "ready")
            state.section = .chat
        }
        await Snapshot.save("folder-chosen", MainView().environment(state))
    }
}
