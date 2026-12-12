// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import SwiftUI

/// What the app's first launch shows over the window: what Baby Blue is, and three steps, the model to
/// download, a web search key and a folder to work in, the last two optional.
struct Welcome: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let model = Brand.defaultModel
        let installed = state.isInstalled(model.id)
        let downloading = state.installer.running
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                AppMark()
                    .fill(.splash)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Welcome to \(Brand.name)").font(Zoom.title2.weight(.semibold))
                    Text("A private assistant that runs on this Mac: chat, your documents, code in your folders, the web and your tools. What you say stays on this Mac, unless you let the model use the web or a connector that reaches out.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            step(1, "Download the model", done: installed,
                 detail: installed ? "\(model.name) is on this Mac."
                    : "\(model.name), \(model.size) GB, runs here on its own. It downloads once.") {
                if !installed {
                    Button(downloading ? "Downloading…" : "Download") {
                        state.download(model.id)
                        state.section = .server
                    }
                    .disabled(downloading)
                }
            }
            step(2, "Add a web search key (optional)", done: state.agent.searchKey?.isEmpty == false,
                 detail: "With a key from Tavily, Exa or another provider, the model can search the web, after asking you. It can read pages you link without one.") {
                Button("Open Settings") { openSettings() }
            }
            step(3, "Choose a folder to work in (optional)", done: state.projects.projects.contains { $0.folder != nil },
                 detail: "The model can read a folder you choose, and in a Code mode change it after asking. You can choose one any time from the folder menu.") {
                Button("Choose Folder…") { state.chooseFolder() }
            }
            HStack {
                Spacer()
                Button("Get Started") {
                    state.defaults.set(true, forKey: AppState.welcomedKey)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    private func step(_ number: Int, _ title: String, done: Bool, detail: String,
                      @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(Color.splash) : AnyShapeStyle(.quaternary)).frame(width: 24, height: 24)
                if done {
                    Image(systemName: "checkmark").font(Zoom.caption.weight(.bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(Zoom.callout.weight(.semibold))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(Zoom.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action()
        }
    }
}

extension AppState {
    static let welcomedKey = "welcomed"
}
