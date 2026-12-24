// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// Connectors: their command lines and secrets read, what's missing said, kept with their secrets
/// in the Keychain alone, written into OpenCode's config as placeholders, and a project's turned
/// on and off in its sessions' rules.
@MainActor
struct ConnectorTests {
    @Test func aCommandLineIsReadAsAShellWouldReadIt() {
        #expect(Connector.words("npx -y @modelcontextprotocol/server-filesystem ~/Documents")
            == ["npx", "-y", "@modelcontextprotocol/server-filesystem", "~/Documents"])
        #expect(Connector.words(#"uvx mcp-server "My Folder" 'it''s' a\ b ''"#) == ["uvx", "mcp-server", "My Folder", "its", "a b", ""])
        #expect(Connector.words("   ").isEmpty)
        #expect(Connector.secrets(in: "API_KEY = abc=1\n\nbad line\nAuthorization=Bearer x y") == ["API_KEY": "abc=1", "Authorization": "Bearer x y"])
    }

    @Test func whatACommandNeedsIsSaid() {
        let path = "/usr/bin:/bin"
        #expect(Connector(name: "A", kind: .local, command: "python3 server.py").problem(path: path) == nil)
        #expect(Connector(name: "A", kind: .local, command: "npx -y something").problem(path: path)?.contains("nodejs.org") == true)
        #expect(Connector(name: "A", kind: .local, command: "uvx thing").problem(path: path)?.contains("astral") == true)
        #expect(Connector(name: "A", kind: .local, command: "").problem(path: path) != nil)
        #expect(Connector(name: "A", kind: .remote, url: "https://example.com/mcp").problem(path: path) == nil)
        #expect(Connector(name: "A", kind: .remote, url: "example.com").problem(path: path) != nil)
        // Its server's name, from its name, apart from the others'.
        #expect(Connector(name: "My Files!", kind: .local).server == "my-files")
        #expect(Connector(name: "My Files", kind: .local, existing: ["my-files"]).server == "my-files-2")
    }

    @Test func connectorsAreKeptTheirSecretsInTheKeychainAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "connectors-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let service = "Baby Blue Tests \(UUID().uuidString)"
        let store = ConnectorStore(file: folder.appending(path: "Connectors.json"), keychainService: service)
        var lab = Connector(name: "Lab", kind: .local, command: "python3 lab.py")
        try store.save(lab, secrets: ["LAB_TOKEN": "s3cret"])
        let web = Connector(name: "Web", kind: .remote, url: "https://example.com/mcp", existing: ["lab"])
        try store.save(web, secrets: [:])
        defer { store.delete(lab.id); store.delete(web.id) }
        let file = try String(contentsOf: folder.appending(path: "Connectors.json"), encoding: .utf8)
        #expect(!file.contains("s3cret"))
        let again = ConnectorStore(file: folder.appending(path: "Connectors.json"), keychainService: service)
        #expect(again.connectors.map(\.name) == ["Lab", "Web"])
        #expect(again.secrets(of: lab.id) == ["LAB_TOKEN": "s3cret"])
        #expect(again.configured().first?.command == ["python3", "lab.py"])
        // A project's are asked; the others' refused; one turned off isn't there at all.
        #expect(again.rules(using: [lab.id]) == [.init(action: "lab_*", resource: "*", effect: "ask"),
                                                  .init(action: "web_*", resource: "*", effect: "deny")])
        lab.enabled = false
        try again.save(lab, secrets: ["LAB_TOKEN": "s3cret"])
        #expect(again.configured().map(\.server) == ["web"])
        #expect(again.rules(using: [lab.id]).map(\.action) == ["web_*"])
    }

    @Test func theConfigNamesSecretsTheEnvironmentHolds() throws {
        var configuration = AgentConfiguration(server: URL(string: "http://127.0.0.1:8000")!, model: "M", apiKey: nil,
                                               context: nil, acceptsImages: false)
        configuration.connectors = [
            AgentConnector(server: "lab", kind: .local, command: ["python3", "lab.py"], url: "", secrets: ["LAB_TOKEN": "s3cret"]),
            AgentConnector(server: "web", kind: .remote, command: [], url: "https://example.com/mcp", secrets: ["Authorization": "Bearer t"]),
        ]
        configuration.path = "/opt/tools/bin:/usr/bin"
        let text = String(decoding: configuration.json, as: UTF8.self)
        #expect(!text.contains("s3cret") && !text.contains("Bearer t"))
        let config = try #require(try JSONSerialization.jsonObject(with: configuration.json) as? [String: Any])
        let servers = try #require((config["mcp"] as? [String: Any])?["servers"] as? [String: Any])
        let lab = try #require(servers["lab"] as? [String: Any])
        #expect(lab["command"] as? [String] == ["python3", "lab.py"])
        #expect(lab["codemode"] as? Bool == false)
        #expect((lab["environment"] as? [String: String])?["LAB_TOKEN"] == "{env:BABY_BLUE_MCP_0_0}")
        // Its process gets its own secret, and nothing of the others', the keys or OpenCode's password.
        let given = try #require(lab["environment"] as? [String: String])
        #expect(given["BABY_BLUE_MCP_1_0"] == "" && given["OPENCODE_SERVER_PASSWORD"] == "" && given["TAVILY_API_KEY"] == "")
        #expect(given["BABY_BLUE_MODEL_KEY"] == "" && given["BABY_BLUE_MCP_0_0"] == nil)
        let web = try #require(servers["web"] as? [String: Any])
        #expect((web["headers"] as? [String: String])?["Authorization"] == "{env:BABY_BLUE_MCP_1_0}")
        let environment = configuration.environment(root: URL(filePath: "/tmp/a"), password: "p", base: ["PATH": "/bin"])
        #expect(environment["BABY_BLUE_MCP_0_0"] == "s3cret" && environment["BABY_BLUE_MCP_1_0"] == "Bearer t")
        #expect(environment["PATH"] == "/opt/tools/bin:/usr/bin")
    }

    @Test func aProjectsConnectorsReachItsSessionAsTheyChange() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let conversation = UUID()
        var place = AgentPlace(directory: folder, instructions: "", rules: [.init(action: "lab_*", resource: "*", effect: "deny")])
        for try await _ in try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: "Hi")],
                                                   with: OpenCodeAgentTests.target, files: folder, again: false, place: place) {}
        place.rules = [.init(action: "lab_*", resource: "*", effect: "ask")]
        for try await _ in try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: "Again")],
                                                   with: OpenCodeAgentTests.target, files: folder, again: false, place: place) {}
        // The same rules a third time aren't sent again.
        for try await _ in try await service.reply(to: conversation, history: [ChatMessage(role: .user, text: "Once more")],
                                                   with: OpenCodeAgentTests.target, files: folder, again: false, place: place) {}
        let requests = OpenCodeAgentTests.requests(in: folder)
        let created = try #require(requests.first { $0["path"] as? String == "/api/session" }?["body"] as? [String: Any])
        #expect((created["permissions"] as? [[String: String]])?.first?["effect"] == "deny")
        let patches = requests.filter { $0["method"] as? String == "PATCH" }
        #expect(patches.count == 1)
        #expect(((patches.first?["body"] as? [String: Any])?["permissions"] as? [[String: String]])?.first?["effect"] == "ask")
    }
}

/// The Connectors settings, pictured where `SPLASH_APP_SNAPSHOTS` names a folder.
@MainActor
struct ConnectorScreenTests {
    @Test func theSettingsListConnectorsAndWhatTheyNeed() async throws {
        let fake = try FakeRuntime("babyblue-connectors", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        let files = Connector(name: "Filesystem", kind: .local, command: "npx -y @modelcontextprotocol/server-filesystem ~/Documents")
        let lab = Connector(name: "Lab Tools", kind: .local, command: "python3 lab_server.py", existing: ["filesystem"])
        let docs = Connector(name: "Team Docs", kind: .remote, url: "https://docs.example.com/mcp", existing: ["filesystem", "lab-tools"])
        for connector in [files, lab, docs] { try state.connectors.save(connector, secrets: [:]) }
        defer { for connector in [files, lab, docs] { state.connectors.delete(connector.id) } }
        await Snapshot.save("connectors-settings", size: CGSize(width: 560, height: 460), ConnectorSettings().environment(state))
        await Snapshot.save("connectors-editor", size: CGSize(width: 520, height: 470),
                            ConnectorEditor(editing: .edit(docs)).environment(state))
        #expect(state.connectors.connectors.count == 3)
    }
}
