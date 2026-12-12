// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import SwiftUI

/// How the app looks: the system's appearance, or always light or dark, kept between launches.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static func kept(_ defaults: UserDefaults) -> AppAppearance {
        defaults.string(forKey: key).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }

    /// Makes every window of the app look this way.
    @MainActor func apply() {
        NSApp.appearance = appearance
    }
}

/// Settings › General: the appearance and the size of the app's text.
struct GeneralSettings: View {
    @Environment(AppState.self) private var state
    @State private var appearance = AppAppearance.system

    var body: some View {
        @Bindable var state = state
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Picker("Text Size", selection: $state.zoom) {
                    ForEach(Zoom.steps, id: \.self) { step in
                        Text(step == 1 ? "100% (Actual Size)" : "\(Int((step * 100).rounded()))%").tag(step)
                    }
                }
            } header: {
                Text("Text Size")
            } footer: {
                Text("Also ⌘+ and ⌘− (View menu); ⌘0 goes back to actual size.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 300)
        .onAppear { appearance = AppAppearance.kept(state.defaults) }
        .onChange(of: appearance) { _, chosen in
            state.defaults.set(chosen.rawValue, forKey: AppAppearance.key)
            chosen.apply()
        }
    }
}
