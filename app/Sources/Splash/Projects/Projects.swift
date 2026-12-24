// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Observation

/// A project: chats that share instructions and a folder. Its chats work in its folder, the user's
/// own where one is chosen, else one Baby Blue keeps for it; its instructions go to each of its chats.
struct Project: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var instructions = ""
    /// A folder of the user's, by path; nil for one Baby Blue keeps.
    var folder: String?
    var created = Date.now
    /// The documents added to it, as their text, in its Documents folder; nil for none.
    var documents: [ProjectDocument]?
    /// The connectors it uses; nil for none.
    var connectors: [UUID]?
    /// The skills it turns on, of those not every chat may use, by name; nil for none.
    var skills: [String]?

    /// General: chats in no other project, as every chat before projects.
    static let generalID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    static let general = Project(id: generalID, name: "General")

    var isGeneral: Bool { id == Self.generalID }
}

/// A document added to a project: its text, which the app converted (`DocumentText`), kept as a
/// file in the project's Documents folder, with its original beside it.
struct ProjectDocument: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    /// The name of the file added.
    let name: String
    /// The name of its text's file in Documents, and of its original's in Documents/Originals.
    let text: String
    let original: String
    let tokens: Int
    var added = Date.now
}

/// A document an agent's session gets: its name, its text's file, and about how many tokens.
struct AgentDocument: Equatable, Sendable {
    let name: String
    let url: URL
    let tokens: Int
}

/// What an agent's session of a chat works with: its project's folder, instructions and documents.
struct AgentPlace: Equatable, Sendable {
    let directory: URL
    let instructions: String
    var documents: [AgentDocument] = []
    /// Its sessions' rules over their agent's: its connectors' tools ask, others' are refused.
    var rules: [AgentClient.Rule] = []
    /// Whether the app keeps the folder, and makes it where it is missing; one of the user's is theirs to keep.
    var own = true
}

/// The projects, one JSON file each in Projects/, General among them, and the one open, whose
/// chats the list shows and a new chat joins.
@MainActor @Observable
final class ProjectStore {
    private(set) var projects: [Project]
    /// The open project.
    var open = Project.generalID {
        didSet { defaults.set(open.uuidString, forKey: Self.openKey) }
    }

    /// Where the projects are kept, and the folders Baby Blue keeps for them.
    let folder: URL
    private let defaults: UserDefaults
    private static let openKey = "openProject"

    init(folder: URL, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var read = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(Project.self, from: Data(contentsOf: $0)) }
        if !read.contains(where: \.isGeneral) { read.append(.general) }
        projects = Self.ordered(read)
        let kept = defaults.string(forKey: Self.openKey).flatMap(UUID.init(uuidString:))
        open = kept.flatMap { id in read.contains { $0.id == id } ? id : nil } ?? Project.generalID
    }

    /// General first, then the others by name.
    private static func ordered(_ projects: [Project]) -> [Project] {
        projects.sorted { a, b in
            if a.isGeneral != b.isGeneral { return a.isGeneral }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Project `id`; General for nil or one that is gone.
    func project(_ id: UUID?) -> Project {
        projects.first { $0.id == (id ?? Project.generalID) } ?? .general
    }

    var current: Project { project(open) }

    /// Makes a project and opens it.
    @discardableResult
    func create(name: String, instructions: String = "", folder: URL? = nil) -> Project {
        let project = Project(name: Self.tidy(name), instructions: instructions, folder: folder?.path(percentEncoded: false))
        projects = Self.ordered(projects + [project])
        write(project)
        open = project.id
        return project
    }

    func update(_ project: Project) {
        guard let index = projects.firstIndex(where: { $0.id == project.id }) else { return }
        var project = project
        project.name = project.isGeneral ? "General" : Self.tidy(project.name)
        projects[index] = project
        projects = Self.ordered(projects)
        write(project)
    }

    /// Sets what a project's editor edits, its name, instructions and folder, on project `id` as
    /// it is now: its documents, skills and connectors change as the editor shows them, and the
    /// project the editor opened with knows none of that. Whether its folder changed.
    @discardableResult
    func edit(_ id: UUID, name: String, instructions: String, folder: String?) -> Bool {
        var project = project(id)
        let moved = project.folder != folder
        project.name = name
        project.instructions = instructions
        project.folder = folder
        update(project)
        return moved
    }

    /// Deletes project `id`, never General, and moves the folder Baby Blue kept for it to the Trash; a
    /// folder of the user's stays where it is. Its chats are the caller's to delete.
    func delete(_ id: UUID) {
        guard id != Project.generalID, let project = projects.first(where: { $0.id == id }) else { return }
        projects.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: file(id))
        // The folder Baby Blue kept for it, which holds its documents, goes to the Trash; a folder of
        // the user's stays.
        let kept = keptFolder(of: project)
        if FileManager.default.fileExists(atPath: kept.path) { try? FileManager.default.trashItem(at: kept, resultingItemURL: nil) }
        if open == id { open = Project.generalID }
    }

    /// The folder project `id`'s chats work in, made where Baby Blue keeps it.
    func place(of id: UUID?) -> AgentPlace {
        let project = project(id)
        let directory = project.folder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? keptFolder(of: project)
        if project.folder == nil { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let documents = (project.documents ?? []).map {
            AgentDocument(name: $0.name, url: documentsFolder(of: project).appending(path: $0.text), tokens: $0.tokens)
        }
        return AgentPlace(directory: directory, instructions: project.instructions, documents: documents, own: project.folder == nil)
    }

    /// Where a project's documents are kept: in the folder Baby Blue keeps for it, inside the folder its
    /// chats work in unless it has one of the user's, where Baby Blue writes nothing.
    func documentsFolder(of project: Project) -> URL {
        keptFolder(of: project).appending(path: "Documents", directoryHint: .isDirectory)
    }

    /// Adds the documents at `urls` to project `id`, converted to text away from the main thread;
    /// returns why those that couldn't be added weren't.
    func addDocuments(_ urls: [URL], to id: UUID) async -> [String] {
        let project = project(id)
        let folder = documentsFolder(of: project)
        let taken = Set((project.documents ?? []).map(\.text))
        let results = await Task.detached(priority: .userInitiated) {
            var taken = taken
            return urls.map { url -> Result<ProjectDocument, Error> in
                do {
                    let text = try DocumentText.text(of: url)
                    try FileManager.default.createDirectory(at: folder.appending(path: "Originals"), withIntermediateDirectories: true)
                    let base = url.deletingPathExtension().lastPathComponent
                    var name = "\(base).md", count = 2
                    while taken.contains(name) || FileManager.default.fileExists(atPath: folder.appending(path: name).path) {
                        name = "\(base) \(count).md"
                        count += 1
                    }
                    taken.insert(name)
                    let original = "\(UUID().uuidString)-\(url.lastPathComponent)"
                    try Data(text.utf8).write(to: folder.appending(path: name), options: .atomic)
                    try FileManager.default.copyItem(at: url, to: folder.appending(path: "Originals/\(original)"))
                    return .success(ProjectDocument(name: url.lastPathComponent, text: name, original: original,
                                                    tokens: DocumentText.tokens(text)))
                } catch {
                    return .failure(error)
                }
            }
        }.value
        guard var current = projects.first(where: { $0.id == id }) else { return [] }
        current.documents = (current.documents ?? []) + results.compactMap { try? $0.get() }
        update(current)
        return results.compactMap { if case .failure(let error) = $0 { error.localizedDescription } else { nil } }
    }

    /// Removes document `document` from project `id`, with its files.
    /// Turns skill `skill` on or off for project `id`.
    func setSkill(_ skill: String, _ used: Bool, in id: UUID) {
        guard var project = projects.first(where: { $0.id == id }) else { return }
        var skills = Set(project.skills ?? [])
        if used { skills.insert(skill) } else { skills.remove(skill) }
        project.skills = skills.isEmpty ? nil : skills.sorted()
        update(project)
    }

    /// Turns connector `connector` on or off for project `id`.
    func setConnector(_ connector: UUID, _ used: Bool, in id: UUID) {
        guard var project = projects.first(where: { $0.id == id }) else { return }
        var connectors = Set(project.connectors ?? [])
        if used { connectors.insert(connector) } else { connectors.remove(connector) }
        project.connectors = connectors.isEmpty ? nil : Array(connectors)
        update(project)
    }

    func removeDocument(_ document: UUID, from id: UUID) {
        guard var project = projects.first(where: { $0.id == id }),
              let removed = project.documents?.first(where: { $0.id == document }) else { return }
        let folder = documentsFolder(of: project)
        try? FileManager.default.removeItem(at: folder.appending(path: removed.text))
        try? FileManager.default.removeItem(at: folder.appending(path: "Originals/\(removed.original)"))
        project.documents?.removeAll { $0.id == document }
        update(project)
    }

    /// The folder Baby Blue keeps for a project with none of the user's: General's as before projects.
    func keptFolder(of project: Project) -> URL {
        folder.appending(path: project.isGeneral ? "General" : project.id.uuidString, directoryHint: .isDirectory)
    }

    private func file(_ id: UUID) -> URL { folder.appending(path: "\(id.uuidString).json") }

    private func write(_ project: Project) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(project).write(to: file(project.id), options: .atomic)
    }

    private static func tidy(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Untitled Project" : String(name.prefix(80))
    }
}
