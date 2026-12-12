// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import SwiftUI

/// Instructions for every chat: who you are and how you like answers, which the model gets in every
/// chat, in every project, before the project's own.
struct InstructionsSettings: View {
    @Environment(AppState.self) private var state
    @State private var text = ""
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(Zoom.body)
                    .frame(minHeight: 220)
                    .scrollContentBackground(.hidden)
                HStack {
                    Spacer()
                    if saved { Text("Saved").foregroundStyle(.secondary) }
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                }
            } header: {
                Text("Instructions for Every Chat")
            } footer: {
                Text("Who you are, what you work on, how you like answers. The model gets these in every chat; a project’s own instructions come after them. New chats use the change.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 420)
        .onAppear { text = (try? String(contentsOf: state.instructionsFile, encoding: .utf8)) ?? "" }
        .onChange(of: text) { saved = false }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: state.instructionsFile)
        } else {
            try? FileManager.default.createDirectory(at: state.instructionsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? (trimmed + "\n").write(to: state.instructionsFile, atomically: true, encoding: .utf8)
        }
        saved = true
    }
}

/// The skills installed: each with what it is for, whether every chat may use it or only the
/// projects that turn it on, Show in Finder and Remove; then Install Skill.
struct SkillSettings: View {
    @Environment(AppState.self) private var state
    @State private var problem: String?
    @State private var removing: Skill?

    var body: some View {
        Form {
            Section {
                if state.skills.skills.isEmpty {
                    Text("No skills yet.").foregroundStyle(.secondary)
                }
                ForEach(state.skills.skills) { skill in
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.name).fontWeight(.medium)
                            Text(skill.description)
                                .font(Zoom.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                            Toggle("Every chat", isOn: Binding(get: { state.skills.everywhere.contains(skill.name) },
                                                                set: { state.skills.setEverywhere(skill.name, $0) }))
                                .toggleStyle(.checkbox)
                                .font(Zoom.caption)
                                .help("Off: only projects that turn it on use it")
                        }
                        Spacer()
                        Button { NSWorkspace.shared.activateFileViewerSelecting([skill.folder.appending(path: "SKILL.md")]) } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("Show in Finder")
                        Button(role: .destructive) { removing = skill } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove \(skill.name)")
                    }
                }
                HStack {
                    Button("Install Skill…") { install() }
                    if let problem { Text(problem).font(Zoom.caption).foregroundStyle(.red) }
                }
            } header: {
                Text("Skills")
            } footer: {
                Text("A skill is a folder with a SKILL.md that teaches the model a task: how to write in your style, fill a form, follow a process. Install one from its folder or a .zip or .skill file. The model uses a skill when its description fits what you ask.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 460)
        .onAppear { state.skills.reload() }
        .confirmationDialog("Remove “\(removing?.name ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Move to Trash", role: .destructive) { if let removing { state.skills.remove(removing.name) } }
        } message: {
            Text("Its folder goes to the Trash.")
        }
    }

    private func install() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Install"
        panel.message = "Choose a skill: a folder with a SKILL.md, or a .zip or .skill file."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try state.skills.install(from: url)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
