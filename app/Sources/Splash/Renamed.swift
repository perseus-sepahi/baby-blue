// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import AppKit
import Foundation
import Security

/// Baby Blue was called Lagoon until 0.9.0. On its first launch after the rename it takes over
/// what Lagoon kept, once, before anything reads it: its folder under Application Support (chats,
/// projects, the agent's data, the voice models) and its logs, under the new name; its Keychain
/// items, under the new service. As it quits, its bundle is renamed where an update left it named
/// Lagoon (`renameBundle`): renamed while it runs, it would no longer find its own resources. Settings and the microphone permission need nothing: they follow the bundle ID,
/// which kept the first name. Nothing is ever overwritten: where both names have a folder, the new
/// one is kept and the old one left as it is.
enum Renamed {
    static let oldName = "Lagoon"

    /// Takes over Lagoon's data, as the app does as it starts.
    static func takeOver(othersRunning: Bool = Renamed.othersRunning) {
        // Not from under a copy that still runs, Lagoon itself among them (the bundle ID is the
        // same): it writes there. The launch after it has quit takes over.
        guard !othersRunning else { return }
        let manager = FileManager.default
        if move(manager, URL.applicationSupportDirectory, from: oldName, to: Brand.folder) {
            // The agent's sessions ran in folders under the old path, which OpenCode keeps: a chat
            // from then goes on in a new session, given the chat so far as every new one is.
            let sessions = URL.applicationSupportDirectory.appending(path: "\(Brand.folder)/Agent/sessions.json")
            if manager.fileExists(atPath: sessions.path) {
                try? manager.moveItem(at: sessions, to: sessions.deletingLastPathComponent().appending(path: "sessions-before-rename.json"))
            }
        }
        _ = move(manager, URL.libraryDirectory.appending(path: "Logs"), from: oldName, to: Brand.folder)
        moveKeychain(from: oldName, to: Brand.keychainService)
    }

    /// Whether another copy of the app runs, under either name.
    static var othersRunning: Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0 != .current }
    }

    /// Moves `parent/from` to `parent/to` where only the first is there; whether it did.
    @discardableResult
    static func move(_ manager: FileManager, _ parent: URL, from: String, to: String) -> Bool {
        let old = parent.appending(path: from, directoryHint: .isDirectory)
        let new = parent.appending(path: to, directoryHint: .isDirectory)
        guard from != to, manager.fileExists(atPath: old.path), !manager.fileExists(atPath: new.path) else { return false }
        return (try? manager.moveItem(at: old, to: new)) != nil
    }

    /// Every generic password of the service `from` kept under `to` instead: each added there,
    /// unless one of its account is there already, then removed from `from`.
    static func moveKeychain(from: String, to: String) {
        guard from != to else { return }
        var found: CFTypeRef?
        let all: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: from,
                                    kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        guard SecItemCopyMatching(all as CFDictionary, &found) == errSecSuccess,
              let items = found as? [[CFString: Any]] else { return }
        for item in items {
            guard let account = item[kSecAttrAccount] as? String else { continue }
            let old = Keychain(service: from, account: account), new = Keychain(service: to, account: account)
            guard let value = try? old.read() else { continue }
            let existing = try? new.read()
            if existing == nil {
                guard (try? new.write(value)) != nil else { continue }
            }
            try? old.write(nil)
        }
    }

    /// `bundle`, the app's, renamed for its name where it is named for the old one, as Sparkle
    /// installs an update in place of the app it updates: as the app quits, for the next launch.
    static func renameBundle(_ manager: FileManager = .default, _ bundle: URL = Bundle.main.bundleURL) {
        guard bundle.lastPathComponent == "\(oldName).app" else { return }
        _ = move(manager, bundle.deletingLastPathComponent(), from: "\(oldName).app", to: "\(Brand.name).app")
    }
}
