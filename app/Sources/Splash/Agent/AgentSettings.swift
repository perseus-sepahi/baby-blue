// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import SwiftUI

/// Baby Blue's Settings window: web search, and connectors.
struct AgentSettings: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            VoiceSettings()
                .tabItem { Label("Voice", systemImage: "speaker.wave.2") }
            InstructionsSettings()
                .tabItem { Label("Instructions", systemImage: "text.quote") }
            SkillSettings()
                .tabItem { Label("Skills", systemImage: "sparkles") }
            ConnectorSettings()
                .tabItem { Label("Connectors", systemImage: "puzzlepiece.extension") }
            WebSearchSettings()
                .tabItem { Label("Web Search", systemImage: "magnifyingglass") }
        }
        .font(Zoom.body)
    }
}

/// Web search, its provider and the user's own key, kept in the Keychain, and the agent's state.
struct WebSearchSettings: View {
    @Environment(AppState.self) private var state
    @State private var provider = WebSearchProvider.tavily
    @State private var key = ""
    @State private var problem: String?
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $provider) {
                    ForEach(WebSearchProvider.allCases) { Text($0.name).tag($0) }
                }
                SecureField("API key", text: $key, prompt: Text("Paste your \(provider.name) key"))
                HStack {
                    Link("Get a \(provider.name) key…", destination: provider.site)
                    Spacer()
                    if saved { Text("Saved").foregroundStyle(.secondary) }
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            } header: {
                Text("Web Search")
            } footer: {
                Text("With a key, the model can search the web; it asks you first. Without one, it can still read pages you link. The key stays in your Keychain and goes only to \(provider.name).")
                    .foregroundStyle(.secondary)
            }
            Section("Agent") {
                LabeledContent("OpenCode", value: phrase)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear {
            provider = state.agent.search ?? .tavily
            key = state.agent.searchKey ?? ""
        }
        .onChange(of: key) { saved = false }
        .onChange(of: provider) { saved = false }
    }

    private var phrase: String {
        guard state.agent.available else { return "Not included in this build" }
        switch state.agent.phase {
        case .stopped: return "Starts with your first message"
        case .starting: return "Starting…"
        case .ready: return "Running"
        case .failed(let why): return why
        }
    }

    private func save() {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try state.searchKeychain.write(trimmed.isEmpty ? nil : trimmed)
            state.defaults.set(provider.rawValue, forKey: "webSearchProvider")
            state.agent.search = provider
            state.agent.searchKey = trimmed.isEmpty ? nil : trimmed
            problem = nil
            saved = true
        } catch {
            problem = error.localizedDescription
        }
    }
}
