// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation
import Observation

/// A connector: an MCP server whose tools the agent can use, started by a command on this Mac or
/// reached at an address. Its secrets, environment variables or headers, are kept in the Keychain,
/// never in a file.
struct Connector: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case local, remote
    }

    var id = UUID()
    var name: String
    var kind: Kind
    /// A local one's command line, as typed.
    var command = ""
    /// A remote one's address (Streamable HTTP).
    var url = ""
    /// Whether it runs at all; each project turns it on for itself too (`Project.connectors`).
    var enabled = true
    /// Its name in OpenCode's config, which names its tools' permissions `<server>_<tool>`: kept as
    /// made, so that a rename leaves rules and sessions alone.
    var server: String

    init(name: String, kind: Kind, command: String = "", url: String = "", existing: Set<String> = []) {
        self.name = name
        self.kind = kind
        self.command = command
        self.url = url
        var base = String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" })
            .split(separator: "-").joined(separator: "-")
        if base.isEmpty { base = "connector" }
        var server = String(base.prefix(24)), count = 2
        while existing.contains(server) {
            server = "\(base.prefix(20))-\(count)"
            count += 1
        }
        self.server = server
    }

    /// A command line in words: spaces apart, except within quotes, and a backslash keeps the next
    /// character.
    static func words(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, escaped = false, started = false
        for character in line {
            if escaped {
                word.append(character)
                escaped = false
            } else if character == "\\" && quote != "'" {
                escaped = true
                started = true
            } else if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started || !word.isEmpty { words.append(word) }
                word = ""
                started = false
            } else {
                word.append(character)
                started = true
            }
        }
        if started || !word.isEmpty { words.append(word) }
        return words
    }

    /// Why it can't start on this Mac, with `path` as the shell's PATH: no command, a program that
    /// isn't there, with what to install, or an address that isn't one; nil where nothing is amiss.
    func problem(path: String) -> String? {
        switch kind {
        case .remote:
            guard let url = URL(string: url.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(url.scheme ?? "")
            else { return "Type its address, starting with https://." }
            return nil
        case .local:
            guard let program = Self.words(command).first else { return "Type the command that starts it." }
            if Self.resolve(program, path: path) != nil { return nil }
            switch (program as NSString).lastPathComponent {
            case "npx", "node", "npm": return "Node.js isn’t installed, or not on your PATH. Install it from nodejs.org."
            case "uvx", "uv": return "uv isn’t installed, or not on your PATH. Install it from docs.astral.sh/uv."
            case "docker": return "Docker isn’t installed, or not on your PATH."
            case "python3", "python": return "Python isn’t installed, or not on your PATH."
            default: return "“\(program)” isn’t installed, or not on your PATH."
            }
        }
    }

    /// The program `program` names: itself where it is a path, else the first of that name in the
    /// folders of `path` that can run.
    static func resolve(_ program: String, path: String) -> String? {
        let manager = FileManager.default
        if program.contains("/") {
            let expanded = (program as NSString).expandingTildeInPath
            return manager.isExecutableFile(atPath: expanded) ? expanded : nil
        }
        return path.split(separator: ":").map { "\($0)/\(program)" }.first { manager.isExecutableFile(atPath: $0) }
    }

    /// Its secrets, as `NAME=value` lines; blank lines and those without = left out.
    static func secrets(in text: String) -> [String: String] {
        var secrets: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { secrets[name] = value }
        }
        return secrets
    }
}

/// A connector as OpenCode's config and environment take it (`AgentConfiguration`).
struct AgentConnector: Equatable, Sendable {
    let server: String
    let kind: Connector.Kind
    let command: [String]
    let url: String
    let secrets: [String: String]
}

/// The connectors, kept in Connectors.json, their secrets in the Keychain.
@MainActor @Observable
final class ConnectorStore {
    private(set) var connectors: [Connector]
    private let file: URL
    private let keychainService: String

    init(file: URL, keychainService: String) {
        self.file = file
        self.keychainService = keychainService
        connectors = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Connector].self, from: $0) } ?? []
    }

    private func keychain(_ id: UUID) -> Keychain {
        Keychain(service: keychainService, account: "Connector \(id.uuidString)")
    }

    /// The secrets of connector `id`, as the Keychain holds them.
    func secrets(of id: UUID) -> [String: String] {
        guard let text = try? keychain(id).read(), let data = text.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// Keeps `connector`, new or changed, and its secrets.
    func save(_ connector: Connector, secrets: [String: String]) throws {
        let text = secrets.isEmpty ? nil : String(decoding: try JSONEncoder().encode(secrets), as: UTF8.self)
        try keychain(connector.id).write(text)
        if let index = connectors.firstIndex(where: { $0.id == connector.id }) {
            connectors[index] = connector
        } else {
            connectors.append(connector)
        }
        write()
    }

    func setEnabled(_ id: UUID, _ enabled: Bool) {
        guard let index = connectors.firstIndex(where: { $0.id == id }) else { return }
        connectors[index].enabled = enabled
        write()
    }

    func delete(_ id: UUID) {
        connectors.removeAll { $0.id == id }
        try? keychain(id).write(nil)
        write()
    }

    /// The servers in use now, which OpenCode is configured with: those turned on.
    func configured() -> [AgentConnector] {
        connectors.filter(\.enabled).map { connector in
            AgentConnector(server: connector.server, kind: connector.kind, command: Connector.words(connector.command),
                           url: connector.url.trimmingCharacters(in: .whitespaces), secrets: secrets(of: connector.id))
        }
    }

    /// The rules of a session in a project that uses `used`: their tools ask; those of the others
    /// turned on are refused.
    func rules(using used: Set<UUID>) -> [AgentClient.Rule] {
        connectors.filter(\.enabled).map { connector in
            AgentClient.Rule(action: "\(connector.server)_*", resource: "*", effect: used.contains(connector.id) ? "ask" : "deny")
        }
    }

    private func write() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(connectors).write(to: file, options: .atomic)
    }
}

/// The PATH of the user's login shell, which an app opened from the Finder doesn't get: where
/// Node, uv and the tools of code sessions are.
enum LoginPath {
    /// What the shell has written so far, read as it comes.
    private final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        private static let marker = "__BABY_BLUE_PATH__"

        /// Takes `data`; whether the PATH's line is whole now.
        func take(_ data: Data) -> Bool {
            lock.withLock {
                text += String(decoding: data, as: UTF8.self)
                return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().contains { $0.hasPrefix(Self.marker) }
            }
        }

        var path: String? {
            lock.withLock {
                text.split(separator: "\n").first { $0.hasPrefix(Self.marker) }.map { String($0.dropFirst(Self.marker.count)) }
                    .flatMap { $0.isEmpty ? nil : $0 }
            }
        }
    }

    /// The PATH the login shell `shell` sets, or nil where it gives none within `timeout`. It is
    /// read up to its own line, not to the output's end, which a job the shell's startup files
    /// leave running would hold open for good; and a shell still running at the limit is killed,
    /// as an interactive one ignores being asked to end.
    static func read(shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
                     timeout: Duration = .seconds(5)) async -> String? {
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        return await Task.detached { waited(shell: shell, seconds: seconds) }.value
    }

    /// Runs the shell and waits for its PATH, on the thread that calls it.
    private static func waited(shell: String, seconds: Double) -> String? {
        let process = Process()
        process.executableURL = URL(filePath: shell)
        process.arguments = ["-ilc", "printf '\\n__BABY_BLUE_PATH__%s\\n' \"$PATH\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let output = Output()
        let done = DispatchSemaphore(value: 0)
        let reading = pipe.fileHandleForReading
        reading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty || output.take(data) {
                handle.readabilityHandler = nil
                done.signal()
            }
        }
        _ = done.wait(timeout: .now() + seconds)
        reading.readabilityHandler = nil
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        return output.path
    }
}
