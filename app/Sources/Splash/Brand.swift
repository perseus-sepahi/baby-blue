// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

/// The app's name and the names of what it keeps for itself, in one place, so that choosing the
/// final name is one change. The Splash runtime it bundles keeps Splash's names: its models, locks
/// and serve records stay in Application Support/Splash, which the `splash` command shares.
enum Brand {
    /// The app's name, as the menus, window, alerts and messages show it.
    static let name = "Baby Blue"
    /// The folder of the app's own data under Application Support, and of its logs under Logs.
    static let folder = "Baby Blue"
    /// The Keychain service under which the app keeps its secrets.
    static let keychainService = "Baby Blue"
    /// The least memory, in GB, of a Mac the app runs on: its default model and the agent with it.
    static let minimumMemory = 48
    /// The model the app suggests first: the uncensored Qwen4, with its vision projector, which the
    /// runtime takes (checked with Splash 1.7.8's own installer).
    static let defaultModel = Catalog.Variant(id: "OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF:Q4_K_M",
                                              name: "Qwen4-35B-A3B-Uncensored", memory: 48, size: 37,
                                              about: "Baby Blue’s default · Uncensored, sees images")
}
