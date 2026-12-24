// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import SwiftUI

/// The open chat's mode, in the composer: Chat, or Code that asks, accepts edits, works on its own
/// or only plans.
struct ModeMenu: View {
    @Environment(AppState.self) private var state
    /// How much it says (`ControlRoom`).
    var room = ControlRoom.full

    var body: some View {
        if state.agent.available {
            let chosen = state.chats.mode
            PopupMenu(header: "Mode", items: ChatMode.allCases.map { mode in
                PopupItem(id: mode.rawValue, title: mode.title, separated: mode == .ask)
            }, chosen: chosen.rawValue, above: true) { id in
                if let mode = ChatMode(rawValue: id) { state.chats.setMode(mode) }
            } label: {
                HStack(spacing: 4) {
                    if room != .least {
                        Image(systemName: chosen.isCode ? "chevron.left.forwardslash.chevron.right" : "bubble.left")
                            .font(Zoom.caption)
                    }
                    Text(room.isShort ? chosen.shortTitle : chosen.title)
                    if room.hasChevrons { MenuChevron() }
                }
                .font(Zoom.callout)
                .foregroundStyle(chosen.isCode ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .fixedSize()
            .help(room.isShort ? "\(chosen.title): \(chosen.help)" : chosen.help)
            .accessibilityLabel("Mode: \(chosen.title)")
        }
    }
}

/// Beside a code conversation: its project's folder, with a terminal there; the files its agent
/// changed, each opening to its diff; and Undo Last Turn. A folder that isn't a git repository
/// shows the files the agent's tools named instead, and offers to track changes.
struct ChangesPanel: View {
    @Environment(AppState.self) private var state
    let conversation: Conversation
    /// Whether it says what it is; not under the bar that opens it, which does (`ChangesBar`).
    var titled = true
    @State private var changes: [AgentClient.FileChange] = []
    /// Whether the changes could be had: not while no model runs.
    @State private var known = true
    @State private var open: Set<String> = []
    @State private var undoing = false
    @State private var tracking = false
    @State private var problem: String?

    var body: some View {
        let folder = state.folder(of: conversation)
        let git = Self.isGitRepository(folder)
        let streaming = state.chats.streaming == conversation.id
        VStack(alignment: .leading, spacing: 10) {
            if titled {
                HStack {
                    Text("Changes").font(Zoom.headline)
                    Spacer()
                    refresh
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text((folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                    .font(Zoom.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if !titled { refresh }
            }
            HStack(spacing: 8) {
                Button("Terminal") { state.openTerminal(in: folder) }
                    .help("Open a terminal in this folder")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            .controlSize(.small)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if git {
                        if changes.isEmpty {
                            Text(streaming ? "Working…" : known ? "No changes yet." : "Changes show once a model runs.")
                                .font(Zoom.callout)
                                .foregroundStyle(.secondary)
                        }
                        ForEach(changes, id: \.file) { change in
                            FileChangeRow(change: change, open: Binding(
                                get: { open.contains(change.file) },
                                set: { if $0 { open.insert(change.file) } else { open.remove(change.file) } }))
                        }
                    } else {
                        Text("This folder isn’t a git repository, so its changes can’t be shown or undone.")
                            .font(Zoom.callout)
                            .foregroundStyle(.secondary)
                        Button("Track Changes…") { tracking = true }
                            .controlSize(.small)
                        let named = Self.filesNamed(by: conversation)
                        if !named.isEmpty {
                            Text("Files the agent changed").font(Zoom.caption.weight(.medium)).foregroundStyle(.secondary).padding(.top, 6)
                            ForEach(named, id: \.self) { file in
                                Label(file, systemImage: "doc").font(Zoom.callout).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem {
                Text(problem).font(Zoom.caption).foregroundStyle(.red)
            }
            Button("Undo Last Turn…") { undoing = true }
                // Not while any reply streams: the chat takes no change then, and the files would go back alone.
                .disabled(!git || state.chats.streaming != nil || conversation.messages.last?.turn == nil)
                .help(git ? "Undo the last turn’s changes to files, and take it out of the chat" : "Needs a git repository")
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.background.secondary)
        .task(id: "\(conversation.id)-\(conversation.messages.count)-\(streaming)-\(state.chatTarget != nil)") { await load() }
        .confirmationDialog("Undo the last turn?", isPresented: $undoing) {
            Button("Undo Last Turn", role: .destructive) {
                Task {
                    // Said once the changes are read again, which would otherwise take it away.
                    var failed: String?
                    do { try await state.undoLastTurn(of: conversation) } catch { failed = error.localizedDescription }
                    await load()
                    problem = failed
                }
            }
        } message: {
            Text("The files go back to how they were before it, and its message and answer leave the chat. Changes you made by hand in that time may be lost.")
        }
        .confirmationDialog("Track this folder’s changes?", isPresented: $tracking) {
            Button("Make It a Git Repository") {
                Task {
                    var failed: String?
                    do { try await state.trackChanges(of: conversation) } catch { failed = error.localizedDescription }
                    await load()
                    problem = failed
                }
            }
        } message: {
            Text("Baby Blue runs git init in “\(folder.lastPathComponent)”. Nothing else in the folder changes; from the next turn, changes show here and can be undone.")
        }
    }

    private var refresh: some View {
        Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
            .buttonStyle(.borderless)
            .help("Refresh")
            .accessibilityLabel("Refresh Changes")
    }

    private func load() async {
        problem = nil
        // Of every turn of the chat, not its last alone.
        var turns: [String] = []
        for turn in conversation.messages.compactMap(\.turn) where turns.last != turn { turns.append(turn) }
        let found = await state.agent.changes(of: conversation.id, with: state.chatTarget, turns: turns)
        guard !Task.isCancelled else { return }
        changes = found ?? []
        known = found != nil || state.agent.session(of: conversation.id) == nil
    }

    /// Whether `folder` is in a git repository: it or a folder over it holds .git.
    static func isGitRepository(_ folder: URL) -> Bool {
        var folder = folder.standardizedFileURL
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) { return true }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }

    /// The files the agent's edits and writes named, in order, once each.
    static func filesNamed(by conversation: Conversation) -> [String] {
        var seen = Set<String>(), files: [String] = []
        for tool in conversation.messages.flatMap({ $0.tools ?? [] }) where ["edit", "write"].contains(tool.name) && tool.status == .done {
            let input = (try? JSONSerialization.jsonObject(with: Data(tool.input.utf8))) as? [String: Any]
            if let path = (input?["path"] ?? input?["filePath"]) as? String, seen.insert(path).inserted { files.append(path) }
        }
        return files
    }
}

/// Over a code conversation in a window with no room for its changes beside it: a bar that opens
/// them under it, over the conversation, and folds them again. The line under it is the
/// transcript's own (`toolbarLine`).
struct ChangesBar: View {
    let conversation: Conversation
    @Binding var open: Bool

    var body: some View {
        VStack(spacing: 0) {
            Button { withAnimation(Motion.settle) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(Zoom.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Changes").font(Zoom.callout.weight(.medium))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(open ? "Hide the files this chat changed" : "Show the files this chat changed")
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                ChangesPanel(conversation: conversation, titled: false)
                    .frame(maxHeight: Zoom.scaled(280))
                    .clipped()
            }
        }
        // Not up under the toolbar, which stays as it is over the other chats.
        .background(.background.secondary, ignoresSafeAreaEdges: [])
        .toolbarLine()
    }
}

/// A file a session changed: its name and counts, opening to its diff.
private struct FileChangeRow: View {
    let change: AgentClient.FileChange
    @Binding var open: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(Zoom.caption2)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .foregroundStyle(.secondary)
                    Text(change.file).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let additions = change.additions { Text("+\(additions)").foregroundStyle(.green) }
                    if let deletions = change.deletions { Text("−\(deletions)").foregroundStyle(.red) }
                }
                .font(Zoom.callout.monospacedDigit())
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if open, let patch = change.patch {
                DiffText(patch: patch)
            }
        }
    }
}

/// A unified diff, its added lines green and removed ones red.
struct DiffText: View {
    let patch: String

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(patch.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(size: Zoom.scaled(11), design: .monospaced))
                        .foregroundStyle(Self.color(of: line))
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Self.background(of: line))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxHeight: 280)
        .background(.background, in: .rect(cornerRadius: 6))
    }

    private static func color(of line: Substring) -> Color {
        line.hasPrefix("@@") ? .secondary : .primary
    }

    private static func background(of line: Substring) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green.opacity(0.15) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red.opacity(0.15) }
        return .clear
    }
}

extension AppState {
    /// The folder `conversation`'s agent works in: its project's (Baby Blue).
    func folder(of conversation: Conversation) -> URL {
        projects.place(of: conversation.project).directory
    }

    /// A terminal of the drawer in `folder` (Baby Blue).
    func openTerminal(in folder: URL) {
        // A folder moved or gone since: a shell started there would start at the disk's top, under the folder's name.
        var isFolder: ObjCBool = false
        let there = FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isFolder) && isFolder.boolValue
        drawer.add(TerminalSession(shell: drawer.shell(), environment: runtime.userEnvironment,
                                   folder: there ? folder : FileManager.default.homeDirectoryForCurrentUser))
        showDrawer(.terminal)
    }

    /// Undoes `conversation`'s last turn: its changes to files and its exchange (Baby Blue).
    func undoLastTurn(of conversation: Conversation) async throws {
        guard let turn = conversation.messages.last?.turn else { return }
        // The files and the chat go back together, or neither does.
        guard chats.streaming == nil else { throw AgentService.Failure(errorDescription: "Wait for the reply under way to end.") }
        try await agent.undo(conversation.id, from: turn, with: chatTarget)
        chats.dropLastExchange(of: conversation.id)
        // With its first turn undone, the session has none of what that turn told it, the project's
        // instructions and documents: the chat's next message begins another, told all of it again.
        if chats.conversations.first(where: { $0.id == conversation.id })?.messages.isEmpty == true { agent.forget([conversation.id]) }
    }

    /// Makes `conversation`'s folder a git repository (Baby Blue).
    func trackChanges(of conversation: Conversation) async throws {
        guard let target = chatTarget else { throw AgentService.Failure(errorDescription: "Start a model first.") }
        try await agent.trackChanges(in: folder(of: conversation), with: target)
    }
}
