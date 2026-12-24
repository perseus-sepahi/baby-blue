// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import SwiftUI

/// What the project editor edits: a new project, or one there is.
enum ProjectEditing: Identifiable {
    case new
    case edit(Project)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let project): project.id.uuidString
        }
    }
}

/// The open project, at the top of the chat list: its name and folder, which open the list of
/// projects to switch to, make one, or edit this one.
struct ProjectSwitcher: View {
    @Environment(AppState.self) private var state
    @Binding var editing: ProjectEditing?
    @State private var listing = false

    var body: some View {
        let current = state.projects.current
        Button { listing.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: current.isGeneral ? "tray" : "folder")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(current.name)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    Text(ProjectRow.where_(current))
                        .font(Zoom.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(Zoom.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(HoverStyle(padding: EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)))
        .help("Switch Project")
        .accessibilityLabel("Project: \(current.name)")
        .popover(isPresented: $listing, arrowEdge: .trailing) {
            ProjectList(editing: $editing, listing: $listing)
                .environment(state)
        }
    }
}

/// The projects to switch to, each with its chats' count, then New Project and Edit.
private struct ProjectList: View {
    @Environment(AppState.self) private var state
    @Binding var editing: ProjectEditing?
    @Binding var listing: Bool

    var body: some View {
        let current = state.projects.current
        VStack(alignment: .leading, spacing: 2) {
            Text("Projects")
                .font(Zoom.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
            ForEach(state.projects.projects) { project in
                Button {
                    state.openProject(project.id)
                    listing = false
                } label: {
                    ProjectRow(project: project, chats: state.chats(in: project.id).count, open: project.id == current.id)
                }
                .buttonStyle(HoverStyle(padding: EdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)))
            }
            Divider().padding(.vertical, 4)
            Button {
                listing = false
                editing = .new
            } label: {
                Label("New Project…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(HoverStyle(padding: EdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)))
            Button {
                listing = false
                editing = .edit(current)
            } label: {
                Label("Edit “\(current.name)”…", systemImage: "slider.horizontal.3").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(HoverStyle(padding: EdgeInsets(top: 5, leading: 8, bottom: 5, trailing: 8)))
        }
        .padding(10)
        .frame(width: 280)
    }
}

/// A project in the list: its name, where its chats work, and how many it has.
struct ProjectRow: View {
    let project: Project
    let chats: Int
    let open: Bool

    /// Where a project's chats work, as the list says it.
    static func where_(_ project: Project) -> String {
        if let folder = project.folder { return (folder as NSString).abbreviatingWithTildeInPath }
        return project.isGeneral ? "Quick chats" : "Baby Blue keeps its files"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: open ? "checkmark" : (project.isGeneral ? "tray" : "folder"))
                .foregroundStyle(open ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(project.name).lineLimit(1)
                Text(Self.where_(project)).font(Zoom.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Text(chats == 1 ? "1 chat" : "\(chats) chats")
                .font(Zoom.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// A project's name, instructions and folder, made or changed; an existing project but General
/// can be deleted from here, its chats with it.
struct ProjectEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let editing: ProjectEditing
    @State private var name = ""
    @State private var instructions = ""
    @State private var folder: String?
    @State private var deleting = false
    @State private var adding = 0
    @State private var problems: [String] = []

    private var project: Project? {
        if case .edit(let project) = editing { project } else { nil }
    }

    var body: some View {
        let general = project?.isGeneral == true
        VStack(alignment: .leading, spacing: 0) {
            Text(project == nil ? "New Project" : general ? "General" : "Edit Project")
                .font(Zoom.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Untitled Project"))
                        .disabled(general)
                }
                Section {
                    TextEditor(text: $instructions)
                        .font(Zoom.body)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Every new chat in this project starts with these: who you are, what it is about, how to answer.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    if let folder {
                        LabeledContent("Folder") {
                            Text((folder as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        HStack {
                            Button("Choose Another…") { choose() }
                            Button("Let Baby Blue Keep Its Files") { self.folder = nil }
                        }
                    } else {
                        LabeledContent("Folder", value: "Baby Blue keeps one for this project")
                        Button("Use a Folder on This Mac…") { choose() }
                    }
                } header: {
                    Text("Files")
                } footer: {
                    Text("The model can read and search what is in this folder when you ask. In chats it can't change anything there.")
                        .foregroundStyle(.secondary)
                }
                documentsSection
                skillsSection
                connectorsSection
            }
            .formStyle(.grouped)
            HStack {
                if let project, !general {
                    Button("Delete Project…", role: .destructive) { deleting = true }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(project == nil ? "Create Project" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 500, height: 760)
        .onAppear {
            name = project?.name ?? ""
            instructions = project?.instructions ?? ""
            folder = project?.folder
        }
        .confirmationDialog("Delete “\(project?.name ?? "")”?", isPresented: $deleting) {
            Button("Delete Project and Its Chats", role: .destructive) {
                if let project { state.deleteProject(project.id) }
                dismiss()
            }
        } message: {
            let count = project.map { state.chats(in: $0.id).count } ?? 0
            Text(project?.folder == nil
                 ? "Its \(count == 1 ? "chat" : "\(count) chats") will be deleted, and the files Baby Blue kept for it moved to the Trash."
                 : "Its \(count == 1 ? "chat" : "\(count) chats") will be deleted. Your folder stays as it is.")
        }
    }

    /// The project's documents, added at once, not on Save: each with its size in tokens and a
    /// button that removes it; added from a picker or dropped on the section.
    @ViewBuilder private var documentsSection: some View {
        if let id = project?.id {
            let documents = state.projects.project(id).documents ?? []
            Section {
                if documents.isEmpty && adding == 0 {
                    Text("No documents yet. Drop files here or add them.")
                        .foregroundStyle(.secondary)
                }
                ForEach(documents) { document in
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(document.name).lineLimit(1).truncationMode(.middle)
                            Text("About \(Format.count(document.tokens)) tokens")
                                .font(Zoom.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            state.projects.removeDocument(document.id, from: id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(document.name)")
                        .accessibilityLabel("Remove \(document.name)")
                    }
                }
                HStack(spacing: 8) {
                    Button("Add Documents…") { pickDocuments(for: id) }
                    if adding > 0 {
                        ProgressView().controlSize(.small)
                        Text("Reading \(adding == 1 ? "a document" : "\(adding) documents")…").foregroundStyle(.secondary)
                    }
                }
                ForEach(problems, id: \.self) { problem in
                    Text(problem).foregroundStyle(.red).font(Zoom.caption)
                }
            } header: {
                Text("Documents")
            } footer: {
                Text("PDF, Word, RTF, HTML, Markdown, text and code. Every new chat in this project gets them: whole while they fit in 30% of the model’s context, otherwise listed for the model to open and search.")
                    .foregroundStyle(.secondary)
            }
            .dropDestination(for: URL.self) { urls, _ in
                add(urls.filter(\.isFileURL), to: id)
                return true
            }
        } else {
            Section("Documents") {
                Text("Add documents once the project is made.").foregroundStyle(.secondary)
            }
        }
    }

    /// The skills, each used here: those every chat uses, and the others as this project turns them
    /// on, at once.
    @ViewBuilder private var skillsSection: some View {
        if let id = project?.id {
            let used = Set(state.projects.project(id).skills ?? [])
            Section {
                if state.skills.skills.isEmpty {
                    Text("No skills yet. Install them in Settings › Skills.").foregroundStyle(.secondary)
                }
                ForEach(state.skills.skills) { skill in
                    let everywhere = state.skills.everywhere.contains(skill.name)
                    Toggle(isOn: Binding(get: { everywhere || used.contains(skill.name) },
                                         set: { state.projects.setSkill(skill.name, $0, in: id) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(skill.name)
                            Text(everywhere ? "Every chat uses it (Settings › Skills)" : skill.description)
                                .font(Zoom.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .disabled(everywhere)
                }
            } header: {
                Text("Skills")
            } footer: {
                Text("A skill set to every chat in Settings is on here too; turn others on for this project alone.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The connectors, each turned on for this project or not, at once.
    @ViewBuilder private var connectorsSection: some View {
        if let id = project?.id {
            let used = Set(state.projects.project(id).connectors ?? [])
            Section {
                if state.connectors.connectors.isEmpty {
                    Text("No connectors yet. Add them in Settings › Connectors.").foregroundStyle(.secondary)
                }
                ForEach(state.connectors.connectors) { connector in
                    Toggle(isOn: Binding(get: { used.contains(connector.id) },
                                         set: { state.projects.setConnector(connector.id, $0, in: id) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(connector.name)
                            if !connector.enabled {
                                Text("Off in Settings").font(Zoom.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Connectors")
            } footer: {
                Text("Their tools ask before they run. A chat already open picks up a change at its next message.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func pickDocuments(for id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = DocumentText.types
        panel.prompt = "Add"
        if panel.runModal() == .OK { add(panel.urls, to: id) }
    }

    private func add(_ urls: [URL], to id: UUID) {
        let readable = urls.filter(DocumentText.reads)
        guard !readable.isEmpty else { return }
        adding += readable.count
        problems = []
        Task {
            let failed = await state.projects.addDocuments(readable, to: id)
            adding -= readable.count
            problems = failed
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose the folder this project's chats work in."
        if panel.runModal() == .OK, let url = panel.url { folder = url.path(percentEncoded: false) }
    }

    private func save() {
        if let project {
            // A chat's session stays in the folder it began in: in another folder, each of the
            // project's chats begins again there at its next message, told of the chat so far.
            if state.projects.edit(project.id, name: name, instructions: instructions, folder: folder) {
                state.agent.forget(Set(state.chats.conversations.filter { ($0.project ?? Project.generalID) == project.id }.map(\.id)))
            }
        } else {
            let made = state.projects.create(name: name, instructions: instructions,
                                             folder: folder.map { URL(filePath: $0, directoryHint: .isDirectory) })
            state.openProject(made.id)
        }
        dismiss()
    }
}
