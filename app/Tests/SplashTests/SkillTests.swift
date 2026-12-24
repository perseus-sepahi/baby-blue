// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Testing

@testable import Splash

/// Skills: read from their SKILL.md, installed from a folder or an archive, every chat's or a
/// project's in a session's rules; and the instructions for every chat in OpenCode's config.
@MainActor
struct SkillTests {
    static let haiku = "---\nname: haiku-writer\ndescription: \"Writes a haiku when asked for one.\"\n---\nThree lines: 5, 7, 5 syllables.\n"

    @Test func aSkillIsReadFromItsFrontMatter() throws {
        let folder = URL(filePath: "/tmp/x")
        let skill = try Skill.read(Self.haiku, folder: folder)
        #expect(skill.name == "haiku-writer" && skill.description == "Writes a haiku when asked for one.")
        #expect(throws: Skill.Failure.self) { try Skill.read("no front matter", folder: folder) }
        #expect(throws: Skill.Failure.self) { try Skill.read("---\nname: Haiku Writer\ndescription: x\n---\n", folder: folder) }
        #expect(throws: Skill.Failure.self) { try Skill.read("---\nname: haiku\n---\n", folder: folder) }
    }

    @Test func skillsInstallFromAFolderOrAnArchiveAndReachSessionsAsAllowed() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "skills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source/haiku-writer", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Self.haiku.write(to: source.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        try "extra".write(to: source.appending(path: "examples.md"), atomically: true, encoding: .utf8)
        let store = SkillStore(folder: root.appending(path: "Baby Blue/Skills", directoryHint: .isDirectory))
        let installed = try store.install(from: source)
        #expect(store.skills.map(\.name) == ["haiku-writer"])
        #expect(FileManager.default.fileExists(atPath: installed.folder.appending(path: "examples.md").path))
        // Installed again from where it is installed, it stays: removed first, it was gone for good.
        try "changed".write(to: installed.folder.appending(path: "examples.md"), atomically: true, encoding: .utf8)
        _ = try store.install(from: installed.folder)
        #expect(try String(contentsOf: installed.folder.appending(path: "examples.md"), encoding: .utf8) == "changed")
        // And again from its source, the new copy takes the earlier one's place, whole.
        _ = try store.install(from: source)
        #expect(try String(contentsOf: installed.folder.appending(path: "examples.md"), encoding: .utf8) == "extra")
        #expect(try FileManager.default.contentsOfDirectory(atPath: installed.folder.deletingLastPathComponent().path).filter { $0.hasPrefix(".installing") }.isEmpty)
        // An archive of another, as a .skill file is.
        let other = root.appending(path: "source/memo-style", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try "---\nname: memo-style\ndescription: Writes memos my way.\n---\nShort.\n".write(to: other.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
        let archive = root.appending(path: "memo-style.skill")
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--keepParent", other.path(percentEncoded: false), archive.path(percentEncoded: false)]
        try zip.run()
        zip.waitUntilExit()
        try store.install(from: archive)
        #expect(store.skills.map(\.name) == ["haiku-writer", "memo-style"])
        // Every chat's are allowed; one only some projects use is refused elsewhere.
        store.setEverywhere("memo-style", false)
        #expect(store.rules(using: []) == [.init(action: "skill", resource: "haiku-writer", effect: "allow"),
                                           .init(action: "skill", resource: "memo-style", effect: "deny")])
        #expect(store.rules(using: ["memo-style"]).allSatisfy { $0.effect == "allow" })
        // Kept for the next launch.
        let again = SkillStore(folder: root.appending(path: "Baby Blue/Skills", directoryHint: .isDirectory))
        #expect(again.everywhere == ["haiku-writer"])
        // Not a skill: said why.
        #expect(throws: Skill.Failure.self) { try store.install(from: root.appending(path: "source")) }
    }

    @Test func theConfigNamesTheSkillsAndTheInstructions() throws {
        var configuration = AgentConfiguration(server: URL(string: "http://127.0.0.1:8000")!, model: "M", apiKey: nil,
                                               context: nil, acceptsImages: false)
        configuration.skillsFolder = "/Baby Blue/Skills"
        configuration.instructionsFile = "/Baby Blue/Instructions.md"
        var config = try #require(try JSONSerialization.jsonObject(with: configuration.json) as? [String: Any])
        #expect(config["skills"] as? [String] == ["/Baby Blue/Skills"])
        #expect(config["instructions"] == nil)
        configuration.instructions = "Call me Reza."
        config = try #require(try JSONSerialization.jsonObject(with: configuration.json) as? [String: Any])
        #expect(config["instructions"] as? [String] == ["/Baby Blue/Instructions.md"])
    }
}
