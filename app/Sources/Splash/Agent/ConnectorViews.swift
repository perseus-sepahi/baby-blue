// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import SwiftUI

/// The connectors (MCP servers): each with whether it runs, how it is or why it can't start, and
/// Edit and Delete; then Add Connector. A project turns each on for itself (`ProjectEditor`).
struct ConnectorSettings: View {
    @Environment(AppState.self) private var state
    @State private var editing: ConnectorEditing?
    @State private var states: [String: String] = [:]
    @State private var path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    @State private var checking = false
    @State private var deleting: Connector?

    var body: some View {
        Form {
            Section {
                if state.connectors.connectors.isEmpty {
                    Text("No connectors yet.").foregroundStyle(.secondary)
                }
                ForEach(state.connectors.connectors) { connector in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: Binding(get: { connector.enabled },
                                                 set: { state.connectors.setEnabled(connector.id, $0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(connector.name).fontWeight(.medium)
                            Text(connector.kind == .local ? connector.command : connector.url)
                                .font(Zoom.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let problem = connector.problem(path: path) {
                                Label(problem, systemImage: "exclamationmark.triangle.fill")
                                    .font(Zoom.caption)
                                    .foregroundStyle(.orange)
                            } else if connector.enabled, let status = states[connector.server] {
                                Text(status.capitalized)
                                    .font(Zoom.caption)
                                    .foregroundStyle(status == "connected" ? .green : .orange)
                            }
                        }
                        Spacer()
                        Button("Edit…") { editing = .edit(connector) }
                        Button(role: .destructive) { deleting = connector } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete \(connector.name)")
                    }
                }
                HStack {
                    Button("Add Connector…") { editing = .new }
                    Spacer()
                    if checking { ProgressView().controlSize(.small) }
                    Button("Check Connectors") { Task { await check() } }
                        .disabled(state.chatTarget == nil || state.connectors.connectors.isEmpty)
                        .help(state.chatTarget == nil ? "Start a model first" : "Start the connectors and show how each is")
                }
            } header: {
                Text("Connectors")
            } footer: {
                Text("A connector is an MCP server whose tools the model can use: a command on this Mac, such as npx or uvx, or an address. Turn each on for the projects that need it in the project’s settings. Its tools ask before they run, like every other tool. Connectors that need you to sign in aren’t supported yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 460)
        .task {
            if let read = await LoginPath.read() { path = read }
            states = await state.agent.connectorStates()
        }
        .sheet(item: $editing) { editing in
            ConnectorEditor(editing: editing).environment(state)
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Connector", role: .destructive) {
                if let deleting { state.connectors.delete(deleting.id) }
            }
        } message: {
            Text("Its settings and secrets are removed from this Mac. Projects that use it stop using it.")
        }
    }

    private func check() async {
        guard let target = state.chatTarget else { return }
        checking = true
        defer { checking = false }
        _ = try? await state.agent.ensure(target)
        // OpenCode starts connectors as they are first asked for, and each takes a moment.
        let wanted = state.connectors.connectors.filter(\.enabled).count
        for _ in 0..<20 {
            states = await state.agent.connectorStates()
            let settled = states.count >= wanted
                && !states.values.contains(where: { $0.hasPrefix("pending") || $0.hasPrefix("connecting") })
            if settled { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}

enum ConnectorEditing: Identifiable {
    case new
    case edit(Connector)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let connector): connector.id.uuidString
        }
    }
}

/// A connector made or changed: its name, how it starts or where it is, and its secrets, as
/// NAME=value lines kept in the Keychain. A new one is on for the open project.
struct ConnectorEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let editing: ConnectorEditing
    @State private var name = ""
    @State private var kind = Connector.Kind.local
    @State private var command = ""
    @State private var url = ""
    @State private var secrets = ""
    @State private var problem: String?

    private var existing: Connector? {
        if case .edit(let connector) = editing { connector } else { nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(existing == nil ? "Add Connector" : "Edit Connector")
                .font(Zoom.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 18)
            Form {
                TextField("Name", text: $name, prompt: Text("Filesystem"))
                Picker("Type", selection: $kind) {
                    Text("Command on This Mac").tag(Connector.Kind.local)
                    Text("Address").tag(Connector.Kind.remote)
                }
                .disabled(existing != nil)
                if kind == .local {
                    TextField("Command", text: $command, prompt: Text("npx -y @modelcontextprotocol/server-filesystem ~/Documents"))
                        .font(Zoom.body.monospaced())
                } else {
                    TextField("Address", text: $url, prompt: Text("https://example.com/mcp"))
                        .font(Zoom.body.monospaced())
                }
                Section {
                    TextEditor(text: $secrets)
                        .font(Zoom.body.monospaced())
                        .frame(minHeight: 70)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text(kind == .local ? "Environment Variables" : "Headers")
                } footer: {
                    Text(kind == .local
                         ? "One NAME=value a line, such as API_KEY=…, for the command. Kept in your Keychain."
                         : "One Name=value a line, such as Authorization=Bearer …, sent with each request. Kept in your Keychain.")
                        .foregroundStyle(.secondary)
                }
                if let problem {
                    Text(problem).foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 520, height: 470)
        .onAppear {
            guard let existing else { return }
            name = existing.name
            kind = existing.kind
            command = existing.command
            url = existing.url
            secrets = state.connectors.secrets(of: existing.id).sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        }
    }

    private func save() {
        var connector = existing ?? Connector(name: name, kind: kind,
                                              existing: Set(state.connectors.connectors.map(\.server)))
        connector.name = name.trimmingCharacters(in: .whitespaces)
        connector.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        connector.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try state.connectors.save(connector, secrets: Connector.secrets(in: secrets))
            if existing == nil { state.projects.setConnector(connector.id, true, in: state.projects.open) }
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
