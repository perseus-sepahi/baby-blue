// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Observation

/// A skill: a folder with a SKILL.md, whose front matter names it and says when to use it, and its
/// body tells the model how. OpenCode offers the skills of Baby Blue's library to the model, which
/// loads one when its description fits the task.
struct Skill: Identifiable, Equatable, Sendable {
    let name: String
    let description: String
    let folder: URL
    var id: String { name }

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The skill whose SKILL.md is `text`, in `folder`; why it isn't one otherwise.
    static func read(_ text: String, folder: URL) throws -> Skill {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { throw Failure(errorDescription: "Its SKILL.md has no front matter (a --- block with name and description).") }
        var fields: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            fields[key] = value
        }
        guard let name = fields["name"], !name.isEmpty else { throw Failure(errorDescription: "Its SKILL.md doesn't name it.") }
        guard name.allSatisfy({ $0.isLowercase || $0.isNumber || $0 == "-" }), name.first?.isLetter == true, name.count <= 64 else {
            throw Failure(errorDescription: "Its name, “\(name)”, isn’t lowercase letters, digits and hyphens.")
        }
        guard let description = fields["description"], !description.isEmpty else {
            throw Failure(errorDescription: "Its SKILL.md doesn't say what it is for (description).")
        }
        return Skill(name: name, description: description, folder: folder)
    }
}

/// The skills installed, each a folder in Skills/, and which chats may use them: every chat, or
/// the projects that turn them on (`Project.skills`).
@MainActor @Observable
final class SkillStore {
    private(set) var skills: [Skill] = []
    /// The skills every chat may use; the others only their projects'.
    private(set) var everywhere: Set<String>
    let folder: URL
    private let settings: URL

    init(folder: URL) {
        self.folder = folder
        settings = folder.deletingLastPathComponent().appending(path: "Skills.json")
        everywhere = (try? Data(contentsOf: settings)).flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
        reload()
    }

    /// The skills as the folder holds them now.
    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        skills = folders.compactMap { folder in
            guard let text = try? String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8) else { return nil }
            return try? Skill.read(text, folder: folder)
        }.sorted { $0.name < $1.name }
    }

    /// Installs the skill at `source`: a folder with a SKILL.md, or a .zip or .skill archive of one,
    /// in place of one of its name; every chat may use it. Returns it.
    @discardableResult
    func install(from source: URL) throws -> Skill {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appending(path: "babyblue-skill-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: scratch) }
        var root = source
        if !((try? source.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false) {
            try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
            let unzip = Process()
            unzip.executableURL = URL(filePath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", source.path(percentEncoded: false), scratch.path(percentEncoded: false)]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else { throw Skill.Failure(errorDescription: "“\(source.lastPathComponent)” isn’t a zip archive.") }
            root = scratch
        }
        // The SKILL.md at the top, or in the one folder an archive holds.
        guard let skillFile = Self.skillFile(in: root) else {
            throw Skill.Failure(errorDescription: "“\(source.lastPathComponent)” holds no SKILL.md.")
        }
        let skill = try Skill.read(try String(contentsOf: skillFile, encoding: .utf8), folder: skillFile.deletingLastPathComponent())
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appending(path: skill.name, directoryHint: .isDirectory)
        // Installed from where it is installed, it is there already: removed first, it would be gone for good.
        if skill.folder.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL {
            // Whole before it takes the earlier copy's place, which a copy that fails then leaves as it was.
            let fresh = folder.appending(path: ".installing-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? manager.removeItem(at: fresh) }
            try manager.copyItem(at: skill.folder, to: fresh)
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: fresh)
            } else {
                try manager.moveItem(at: fresh, to: destination)
            }
        }
        everywhere.insert(skill.name)
        save()
        reload()
        return Skill(name: skill.name, description: skill.description, folder: destination)
    }

    private static func skillFile(in root: URL) -> URL? {
        let manager = FileManager.default
        let top = root.appending(path: "SKILL.md")
        if manager.fileExists(atPath: top.path) { return top }
        let inside = ((try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" }
            .map { $0.appending(path: "SKILL.md") }
            .filter { manager.fileExists(atPath: $0.path) }
        return inside.count == 1 ? inside[0] : nil
    }

    func remove(_ name: String) {
        guard let skill = skills.first(where: { $0.name == name }) else { return }
        try? FileManager.default.trashItem(at: skill.folder, resultingItemURL: nil)
        everywhere.remove(name)
        save()
        reload()
    }

    func setEverywhere(_ name: String, _ on: Bool) {
        if on { everywhere.insert(name) } else { everywhere.remove(name) }
        save()
    }

    /// A session's rules for the skills, in a project that turns on `used`: those every chat may use
    /// and the project's are allowed, the others refused.
    func rules(using used: Set<String>) -> [AgentClient.Rule] {
        skills.map { skill in
            AgentClient.Rule(action: "skill", resource: skill.name,
                             effect: everywhere.contains(skill.name) || used.contains(skill.name) ? "allow" : "deny")
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(everywhere).write(to: settings, options: .atomic)
    }
}
