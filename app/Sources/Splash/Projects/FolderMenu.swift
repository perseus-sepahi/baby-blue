// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import SwiftUI

/// The folder the open chat works in, in the composer: the projects with a folder of the user's to
/// switch to, Choose Folder… to browse for another, and No Folder for General's quick chats.
struct FolderMenu: View {
    @Environment(AppState.self) private var state
    /// How much it says (`ControlRoom`).
    var room = ControlRoom.full

    private static let choose = "choose"
    private static let none = "none"

    var body: some View {
        if state.agent.available {
            let current = state.projects.current
            let folders = state.projects.projects.filter { $0.folder != nil }
            PopupMenu(header: "Work In", items: folders.map { project in
                PopupItem(id: project.id.uuidString, title: project.name,
                          badge: project.folder.map { ($0 as NSString).abbreviatingWithTildeInPath })
            } + [PopupItem(id: Self.choose, title: "Choose Folder…", separated: !folders.isEmpty),
                 PopupItem(id: Self.none, title: "No Folder (General)")],
                      chosen: current.folder == nil ? (current.isGeneral ? Self.none : nil) : current.id.uuidString,
                      above: true) { id in
                switch id {
                case Self.choose: state.chooseFolder()
                case Self.none: state.openProject(Project.generalID)
                default: if let project = UUID(uuidString: id) { state.openProject(project) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: current.folder == nil ? "folder.badge.plus" : "folder")
                        .font(Zoom.caption)
                    if room.namesFolder {
                        Text(current.folder.map { URL(filePath: $0).lastPathComponent } ?? (current.isGeneral ? "Folder" : current.name))
                            .frame(maxWidth: 140, alignment: .leading)
                    }
                    if room.hasChevrons { MenuChevron() }
                }
                .font(Zoom.callout)
                .foregroundStyle(current.folder == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .fixedSize()
            .help(current.folder.map { "Working in \(($0 as NSString).abbreviatingWithTildeInPath)" } ?? "Choose a folder for the model to work in")
            .accessibilityLabel(current.folder.map { "Folder: \(URL(filePath: $0).lastPathComponent)" } ?? "Choose Folder")
        }
    }
}

extension AppState {
    /// Browses for a folder for the model to work in (`workIn`).
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Work Here"
        panel.message = "Choose a folder for \(Brand.name) to work in. The model can read and search it, and in a Code mode change it after asking."
        if panel.runModal() == .OK, let url = panel.url { workIn(url) }
    }

    /// Works in `folder`: the project that uses it opens, or one named after it is made with it. A
    /// new chat that was a Chat becomes Code · Ask, which asks before each change.
    func workIn(_ folder: URL) {
        // Not while a new chat's first message is being taken (`openProject`).
        guard !chats.sendingFirstMessage else { return }
        let folder = folder.standardizedFileURL
        let using = projects.projects.first { project in
            project.folder.map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL.path == folder.path } ?? false
        }
        let project = using ?? projects.create(name: folder.lastPathComponent, folder: folder)
        openProject(project.id)
        if chats.current == nil, chats.mode == .chat { chats.setMode(.ask) }
        draft.focus()
    }
}
