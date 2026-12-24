// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation

/// What a code chat's agent does without asking, in Accept Edits and in Auto. OpenCode asks the app
/// before every change and command, as in Ask, and this answers those it finds nothing wrong with;
/// the user gets the rest, with why. OpenCode's own rules can't tell them apart: they match a
/// command's words, so `echo hi > ~/.zshrc` is an echo to them.
///
/// In both, a command that only looks goes ahead, wherever it looks, unless it looks at what holds
/// keys, passwords or private data; and so does a change to a file in the project's folder. In Auto
/// a project's own tools, tests and scripts run too. What deletes, goes online, changes something
/// outside the folder, or isn't known, asks.
///
/// It is a check, not a sandbox: a project's own scripts and tests, run unasked in Auto, can do what
/// any program of the user's can. So what it doesn't know, or can't read, it asks about.
struct AutoReview: Sendable {
    enum Verdict: Equatable, Sendable {
        case allow
        /// The user decides; why, as a sentence for the card, where there is more to say than what
        /// is asked.
        case ask(String?)
    }

    /// How much goes ahead unasked.
    enum Level: Sendable {
        /// Accept Edits: changes to the folder's files, and commands that only look.
        case edits
        /// Auto: a project's own tools, tests and scripts too.
        case auto
    }

    enum Reason {
        static let deletes = "It deletes files."
        static let online = "It can go online."
        static let outside = "It changes something outside the project’s folder."
        static let secrets = "It touches a file that may hold secrets."
        static let keys = "It can show saved keys and passwords."
        static let gitFiles = "It touches git’s own files."
        static let gitWork = "It can discard, rewrite or send work in git."
        static let administrator = "It runs as administrator."
        static let publishes = "It can install or publish something."
        static let unreadable = "\(Brand.name) can’t tell what it would do."
        static let home = "The project’s folder holds your whole home folder."
        static func unknown(_ program: String) -> String { "\(Brand.name) doesn’t know “\(program)”." }
        /// It runs a program, which Accept Edits asks about: the question says as much.
        fileprivate static let runs = ""
    }

    /// The project's folder, its links resolved.
    fileprivate let folder: String
    fileprivate let home: String
    /// Whether the folder holds the user's home, where inside the folder says nothing of safe.
    private let holdsHome: Bool
    fileprivate let level: Level
    /// Where files that don't last are kept, which a command may write in.
    fileprivate let temporary: [String]
    /// Whether commands run in zsh, which takes a variable's value in arithmetic as a number alone.
    fileprivate let zsh: Bool

    init(folder: URL, level: Level = .auto, home: URL = FileManager.default.homeDirectoryForCurrentUser,
         temporary: [String]? = nil, shell: String? = ProcessInfo.processInfo.environment["SHELL"]) {
        let path = folder.standardizedFileURL.path
        self.folder = Self.real(path) ?? path
        self.level = level
        self.home = Self.real(home.standardizedFileURL.path) ?? home.path
        holdsHome = self.folder == "/" || self.home == self.folder || self.home.hasPrefix(self.folder + "/")
        let places = temporary ?? [NSTemporaryDirectory(), "/tmp", "/var/tmp"]
        self.temporary = places.compactMap { Self.real(URL(filePath: $0).standardizedFileURL.path) }
        zsh = (shell ?? "/bin/zsh").hasSuffix("zsh")
    }

    /// Whether `request` may go ahead, made by a call of `tool` given `input`, its arguments as
    /// JSON: a command's whole line is there, and the folder it runs in. `allowed` are the folders
    /// outside the project's the user let this call work in.
    func verdict(on request: PermissionRequest, tool: String? = nil, input: String?, allowed: [String] = []) -> Verdict {
        guard !request.resources.isEmpty else { return .ask(nil) }
        let given = input.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        let line = given?["command"] as? String
        switch request.action {
        case "edit", "write":
            if holdsHome { return .ask(Reason.home) }
            let review = Review(rules: self, folders: [folder], allowed: allowed)
            return request.resources.lazy.compactMap { review.concern(writing: $0) }.first.map { .ask($0) } ?? .allow
        case "shell":
            if holdsHome { return .ask(Reason.home) }
            guard let line else { return .ask(Reason.unreadable) }
            return verdict(line: line, in: given?["workdir"] as? String, named: request.resources, allowed: allowed)
        case "external_directory":
            if holdsHome { return .ask(Reason.home) }
            let folders = request.resources.map { $0.hasSuffix("/*") ? String($0.dropLast(2)) : $0 }
            switch tool {
            // The command says what it does there: its own question follows, and is the one to ask.
            case "shell"?:
                guard let line else { return .ask(nil) }
                return verdict(line: line, in: given?["workdir"] as? String, named: nil, allowed: allowed + folders)
            // Looking is no harm, away from what is private.
            case "read"?, "glob"?, "list"?, "grep"?:
                let named = ["path", "filePath", "file", "directory"].compactMap { given?[$0] as? String }
                let search = tool == "grep"
                for path in folders + named {
                    let real = Self.real(expanded(path)) ?? expanded(path)
                    if isPrivate(real) || search && isBroad(real) { return .ask(Reason.secrets) }
                }
                return .allow
            // A change there is the user's to allow, but for a file where files that don't last are kept.
            case "edit"?, "write"?:
                let review = Review(rules: self, folders: [folder], allowed: allowed)
                let named = ["path", "filePath", "file"].compactMap { given?[$0] as? String }
                guard !named.isEmpty else { return .ask(Reason.outside) }
                return named.lazy.compactMap { review.concern(writing: $0) }.first.map { .ask($0) } ?? .allow
            default: return .ask(nil)
            }
        default:
            // The web, connectors, and anything new to the app.
            return .ask(nil)
        }
    }

    private func verdict(line: String, in directory: String?, named: [String]?, allowed: [String]) -> Verdict {
        guard let script = ShellScript(line) else { return .ask(Reason.unreadable) }
        // OpenCode reads the line too. Where the two find other commands in it, neither is believed.
        if let named, !Self.agree(script, with: named) { return .ask(Reason.unreadable) }
        var review = Review(rules: self, folders: [folder], allowed: allowed)
        if let directory, !directory.isEmpty {
            let place = expanded(directory)
            review.folders = [place.hasPrefix("/") ? place : folder + "/" + place]
            if let concern = review.concern(reading: directory) { return .ask(concern) }
        }
        guard let concern = review.concern(steps: script.steps) else { return .allow }
        return .ask(concern.isEmpty ? nil : concern)
    }

    /// The commands OpenCode leaves out of those it names: it follows a `cd` itself, and what sets
    /// the shell's own variables is no command to it.
    private static let unnamed: Set = ["cd", "pushd", "export", "unset", "local", "declare", "typeset", "readonly"]

    /// Whether `script`'s commands are those OpenCode named, `named`, each one simple command of
    /// the line, or what a group of them redirects to.
    static func agree(_ script: ShellScript, with named: [String]) -> Bool {
        func name(_ command: ShellScript.Command) -> String { command.words[0].literal ?? "$" }
        var theirs: [String] = []
        for text in named {
            guard let step = ShellScript(text)?.steps.first, case .command(let command) = step else { return false }
            if !command.words.isEmpty { theirs.append(name(command)) }
        }
        let ours = script.commands.map(name)
        return ours.filter { !unnamed.contains($0) }.sorted() == theirs.filter { !unnamed.contains($0) }.sorted()
    }

    // MARK: Paths

    /// `path` with a ~ it starts with as the home.
    fileprivate func expanded(_ path: String) -> String {
        path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }

    private static func within(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder == "/" ? "/" : folder + "/")
    }

    /// Why changing the file at `real`, written `written`, needs the user.
    fileprivate func concern(changing real: String, written: String, allowed: [String]) -> String? {
        if Self.within(real, folder) {
            // As written, and as it is once links are followed.
            let inside = real.dropFirst(folder.count).split(separator: "/").map { $0.lowercased() }
            for parts in [written.split(separator: "/").map { $0.lowercased() }, inside] {
                if parts.contains(".git") { return Reason.gitFiles }
                if let name = parts.last, Self.holdsEnvironment(name) { return Reason.secrets }
            }
            return nil
        }
        if isPrivate(real) { return Reason.secrets }
        return (allowed + temporary).contains { Self.within(real, Self.real($0) ?? $0) } ? nil : Reason.outside
    }

    /// Why looking at `real`, written `written`, needs the user.
    fileprivate func concern(looking real: String, written: String) -> String? {
        let parts = written.split(separator: "/").map { $0.lowercased() }
        let found = real.split(separator: "/").map { $0.lowercased() }
        if parts.contains(".git") || found.contains(".git") { return Reason.gitFiles }
        if Self.within(real, folder) {
            return [parts.last, found.last].contains { $0.map(Self.holdsEnvironment) ?? false } ? Reason.secrets : nil
        }
        return isPrivate(real) || isPrivate(expanded(written)) ? Reason.secrets : nil
    }

    /// A project's file of keys: .env and .env.local, but not the examples of them.
    private static func holdsEnvironment(_ name: String) -> Bool {
        (name == ".env" || name.hasPrefix(".env.")) && ![".example", ".sample", ".template"].contains(where: name.hasSuffix)
    }

    /// The folders and files that hold keys, passwords and what was typed, by name.
    private static let privateNames: Set = [
        ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".netrc", ".npmrc", ".pypirc", ".git-credentials", ".pgpass", ".my.cnf",
        ".password-store", ".htpasswd", ".vault-token", ".terraformrc", ".boto", ".s3cfg", "keychains", "sudoers", "master.passwd",
        ".zsh_history", ".bash_history", ".python_history", ".node_repl_history", ".lesshst", ".mysql_history", ".psql_history", ".sqlite_history",
    ]
    /// What macOS keeps private in a Library, and under its Application Support the browsers' and
    /// password managers' own folders.
    private static let privateLibrary: Set = ["mail", "messages", "safari", "cookies", "keychains", "accounts", "calendars", "passes",
                                              "identityservices", "homekit", "suggestions", "biome"]
    private static let privateSupport: Set = ["addressbook", "google", "firefox", "bravesoftware", "microsoft edge", "arc", "chromium", "vivaldi",
                                              "com.operasoftware.opera", "1password", "bitwarden", "keepassxc", "com.apple.tcc", "callhistorydb",
                                              "knowledge", "signal", "telegram desktop", "whatsapp"]
    private static let privateSettings: Set = ["gh", "gcloud", "op", "rclone", "doctl", "hub", "heroku", "stripe", "sops", "containers"]
    private static let privateWords: Set = ["secret", "secrets", "password", "passwords", "passwd", "credential", "credentials", "token", "tokens",
                                            "apikey", "apikeys", "privatekey"]

    /// Whether `path`, outside the project, is where keys, passwords or private data are kept: by
    /// the folders it is in, or by its own name.
    func isPrivate(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        if parts.contains(where: Self.privateNames.contains) { return true }
        for (above, below) in zip(parts, parts.dropFirst()) where above == ".config" && Self.privateSettings.contains(below) { return true }
        if let library = parts.firstIndex(of: "library"), library + 1 < parts.count {
            if Self.privateLibrary.contains(parts[library + 1]) { return true }
            if parts[library + 1] == "application support", library + 2 < parts.count {
                if Self.privateSupport.contains(parts[library + 2]) { return true }
                // The app's own: OpenCode's settings there name the model server's key.
                if parts[library + 2] == Brand.name.lowercased(), library + 3 < parts.count, parts[library + 3] == "agent" { return true }
            }
        }
        guard let name = parts.last else { return false }
        if Self.holdsEnvironment(name) || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: name.hasPrefix) { return true }
        if ["pem", "key", "p12", "pfx", "keystore", "jks", "kdbx", "ppk"].contains((name as NSString).pathExtension) { return true }
        return name.split(whereSeparator: { "._- ".contains($0) }).contains { Self.privateWords.contains(String($0)) }
    }

    /// Whether `path` is a folder over what is private, which a search of all that is in it would read.
    func isBroad(_ path: String) -> Bool {
        path == "/" || path == home || home.hasPrefix(path + "/") || path == home + "/Library" || path == home + "/Library/Application Support"
            || ["/etc", "/private", "/private/etc", "/var", "/private/var", "/Users", "/Library", "/Volumes"].contains(path)
    }

    /// `path` with its links resolved, as far as it exists; nil for one through a link to nothing,
    /// which would be made wherever the link points, or up from a folder that doesn't exist.
    fileprivate static func real(_ path: String) -> String? {
        var path = path, rest: [String] = []
        while true {
            if let resolved = realpath(path, nil) {
                defer { free(resolved) }
                let base = String(cString: resolved)
                return rest.isEmpty ? base : (base == "/" ? "" : base) + "/" + rest.reversed().joined(separator: "/")
            }
            var info = stat()
            if path.isEmpty || path == "/" || lstat(path, &info) == 0 { return nil }
            let last = (path as NSString).lastPathComponent
            if last == ".." { return nil }
            rest.append(last)
            path = (path as NSString).deletingLastPathComponent
        }
    }

    // MARK: The commands it knows

    fileprivate static let deleting: Set = ["rm", "rmdir", "unlink", "shred", "srm", "trash"]
    fileprivate static let administrating: Set = ["sudo", "su", "doas"]
    fileprivate static let online: Set = ["curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "ncat", "telnet", "ftp", "ping", "dig", "host",
                                          "nslookup", "http", "gh", "brew", "npx", "bunx", "pnpx", "aws", "gcloud", "az", "docker", "podman",
                                          "kubectl", "terraform", "vercel", "netlify", "heroku", "firebase", "fly", "flyctl"]
    fileprivate static let installers: Set = ["npm", "pnpm", "yarn", "bun", "pip", "uv", "poetry", "pipenv", "cargo", "go", "bundle", "deno"]
    /// Commands that show what the shell and the Keychain hold.
    fileprivate static let showingKeys: Set = ["printenv", "security", "pbpaste"]
    /// Commands whose words are text, not files.
    fileprivate static let texts: Set = ["echo", "printf", "true", "false", "pwd", "tr", "expr", ":", "exit", "wait", "basename", "dirname", "sleep",
                                         "seq", "uname", "sw_vers", "whoami", "id", "groups", "which", "whereis", "type", "hash", "ps", "pgrep", "[",
                                         "test", "uptime", "cal", "locale", "nproc", "getconf", "tty", "vm_stat", "break", "continue", "shift"]
    fileprivate static let searches: Set = ["grep", "egrep", "fgrep", "rg", "ag", "sed", "awk", "jq", "yq"]
    /// Commands whose options hold separators, not files, as cut -d/.
    fileprivate static let delimited: Set = ["cut", "column", "paste"]
    /// Commands that only look at the files they are given.
    fileprivate static let looking: Set = [
        "ls", "cat", "head", "tail", "wc", "tree", "file", "stat", "du", "df", "sort", "uniq", "diff", "cmp", "comm", "nl", "od", "xxd",
        "hexdump", "strings", "md5", "md5sum", "shasum", "sha1sum", "sha256sum", "cksum", "realpath", "readlink", "find", "fd",
        "fold", "rev", "join", "tac", "expand", "unexpand", "fmt", "zcat", "gzcat", "bzcat", "xzcat", "nm", "otool", "size", "lipo", "objdump",
        "llvm-objdump", "llvm-nm", "dwarfdump", "dyld_info", "c++filt", "swift-demangle", "mdls", "mdfind", "plutil", "sysctl", "system_profiler",
        "lsof", "base64", "zipinfo", "unzip", "tar", "codesign", "defaults", "date", "hostname",
    ]
    /// Commands that only look whatever words they are given, an option among them: what `xargs` may run.
    fileprivate static let supplied: Set = ["cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "ls", "stat", "du", "md5", "md5sum", "shasum",
                                            "sha1sum", "sha256sum", "cksum", "basename", "dirname", "echo", "strings", "nl", "realpath", "readlink"]
    /// Commands that make and change the files they are given, and no others.
    fileprivate static let changing: Set = ["tee", "touch", "mkdir", "cp", "mv", "ln", "chmod", "split"]
    /// Tools that build, check and test a project.
    fileprivate static let tools: Set = [
        "cmake", "ctest", "ninja", "meson", "swiftc", "xcodebuild", "rustc", "gcc", "g++", "clang", "clang++", "cc", "c++", "javac", "java",
        "kotlinc", "pytest", "mypy", "ruff", "black", "flake8", "isort", "pylint", "pyright", "coverage", "tsc", "eslint", "prettier", "jest",
        "vitest", "vite", "mocha", "webpack", "rollup", "esbuild", "rspec", "rubocop", "latexmk", "pdflatex", "xelatex", "bibtex",
        "swiftlint", "swiftformat", "golangci-lint", "shellcheck", "shfmt", "clang-format", "clang-tidy", "gofmt", "rustfmt",
    ]
    /// The tools with subcommands, and those that neither install nor send.
    fileprivate static let subcommands: [String: Set<String>] = [
        "npm": ["run", "run-script", "test", "t", "start", "ls", "list", "-v", "--version"],
        "pnpm": ["run", "test", "exec", "list", "ls", "-v", "--version"],
        "yarn": ["run", "test", "-v", "--version"],
        "bun": ["run", "test", "-v", "--version"],
        "deno": ["run", "test", "fmt", "lint", "check", "bench", "task", "--version"],
        "pip": ["list", "show", "freeze", "check", "--version"],
        "uv": ["run", "tree", "--version"],
        "poetry": ["run", "check", "show", "--version"],
        "pipenv": ["run", "graph", "--version"],
        "bundle": ["exec", "check", "list", "--version"],
        "cargo": ["build", "b", "check", "c", "test", "t", "run", "r", "bench", "clippy", "fmt", "doc", "tree", "metadata", "--version"],
        "go": ["build", "test", "run", "vet", "fmt", "list", "env", "version", "doc"],
        "swift": ["build", "test", "run", "format", "--version"],
        "dotnet": ["build", "test", "run", "format", "--version", "--info"],
        "mix": ["test", "compile", "format"],
        "dart": ["test", "analyze", "format", "run", "--version"],
        "flutter": ["test", "analyze", "--version"],
        "gradle": ["build", "test", "check", "assemble", "tasks", "--version"],
        "mvn": ["test", "compile", "package", "verify", "-v", "--version"],
    ]
    /// The interpreters, and their options that take code in the command itself.
    fileprivate static let interpreters: [String: [String]] = [
        "python": ["-c"], "node": ["-e", "-p", "--eval", "--print", "--import", "--loader", "--experimental-loader"],
        "ruby": ["-e"], "php": ["-r", "-B", "-R", "-E"], "Rscript": ["-e"], "bash": ["-c", "-s"], "sh": ["-c", "-s"], "zsh": ["-c", "-s"],
        "tsx": ["-e", "-p", "--eval", "--print"], "ts-node": ["-e", "-p", "--eval", "--print"], "swift": ["-e"], "bun": ["-e", "-p", "--eval", "--print"],
    ]
    /// The options of commands otherwise allowed that run another command, write a file, sign or send.
    fileprivate static let refused: [String: [String]] = [
        "find": ["-ok", "-fprint", "-fls"],
        "fd": ["-x", "-X", "--exec"],
        "rg": ["--pre", "--hostname-bin"],
        "ag": ["--pager"],
        "file": ["-C", "--compile"],
        "dwarfdump": ["-o", "--out-file"],
        "sort": ["--compress-program", "-o", "--output"],
        "tree": ["-o"],
        "xxd": ["-r"],
        "base64": ["-o", "--output"],
        "git": ["-O", "--open-files-in-pager", "--ext-diff", "--textconv", "--output"],
        "go": ["-exec", "-toolexec", "-w"],
        "cmake": ["-E", "-P"],
        "printf": ["-v"],
        "uv": ["--with"],
        "date": ["-s", "--set"],
        "sysctl": ["-w"],
        "hostname": ["-s", "-f"],
        "xcodebuild": ["-exportArchive", "-allowProvisioningUpdates"],
        "latexmk": ["-shell-escape", "--shell-escape", "-e", "-r"],
        "pdflatex": ["-shell-escape", "--shell-escape"],
        "xelatex": ["-shell-escape", "--shell-escape"],
    ]

    /// The variables a command may be given before its name: others, as PATH, change what runs.
    fileprivate static let settings: Set = ["CI", "DEBUG", "FORCE_COLOR", "LANG", "LC_ALL", "NODE_ENV", "NO_COLOR", "PORT",
                                            "PYTHONDONTWRITEBYTECODE", "PYTHONPATH", "PYTHONUNBUFFERED", "RUST_BACKTRACE", "RUST_LOG", "TZ"]
    /// The variables a line may read without setting them: plain facts of the Mac and the shell.
    fileprivate static let facts: Set = ["HOME", "PWD", "OLDPWD", "USER", "LOGNAME", "TMPDIR", "SHELL", "LANG", "PATH", "HOSTNAME", "HOST", "UID",
                                         "EUID", "RANDOM", "SECONDS", "LINENO", "OSTYPE", "MACHTYPE", "COLUMNS", "LINES", "TERM", "PPID", "SHLVL"]

    /// Whether a variable of this name is one the shell or a tool acts on, which a line of the
    /// agent's must not set: PATH, IFS, GIT_DIR, PYTHONPATH and their like.
    fileprivate static func acts(_ name: String) -> Bool {
        if facts.contains(name) { return true }
        let upper = name.uppercased()
        if ["IFS", "ENV", "ZDOTDIR", "NULLCMD", "READNULLCMD", "PS4", "EDITOR", "VISUAL", "PAGER", "MANPAGER", "BROWSER", "SDKROOT", "DEVELOPER_DIR",
            "TOOLCHAINS", "CC", "CXX", "KUBECONFIG", "GNUPGHOME", "MAKEFLAGS", "CFLAGS", "CXXFLAGS", "LDFLAGS", "TMPPREFIX", "HISTFILE",
            "PROMPT_COMMAND", "ARGV", "STATUS", "FIGNORE", "HISTCHARS", "WATCH", "PSVAR", "PROMPT", "GOROOT", "GOFLAGS", "GOBIN", "GOENV",
            "GOPROXY", "GOCACHE", "GOTOOLCHAIN", "OPTIND", "OPTARG", "REPLY", "POSIXLY_CORRECT"].contains(upper) { return true }
        if upper.hasSuffix("PATH") || upper.hasSuffix("_OPTIONS") || upper.hasSuffix("_OPTS") || upper.hasSuffix("_HOME") { return true }
        return ["DYLD_", "LD_", "GIT_", "PYTHON", "NODE_", "NPM_", "RUBY", "PERL", "LESS", "XDG_", "RIPGREP_", "FZF_", "CARGO_", "RUST", "JAVA_",
                "MAVEN_", "GRADLE_", "SSH_", "AWS_", "DOCKER_", "HTTP", "ALL_PROXY", "NO_PROXY", "FTP_", "XCRUN_", "SWIFT_", "BUNDLE_", "GEM_",
                "PIP_", "UV_", "VIRTUAL_ENV", "CONDA", "HOMEBREW_", "OPENCODE", "BABY_BLUE", "ZSH", "BASH", "LC_", "TERM"].contains(where: upper.hasPrefix)
    }

    /// Whether a variable of this name may hold a key.
    fileprivate static func keyed(_ name: String) -> Bool {
        name.uppercased().contains(/KEY|TOKEN|SECRET|PASS|CREDENTIAL|AUTH|BABY_BLUE|OPENCODE/)
    }
}

/// The review of one line: where it runs, and what it has set by each of its commands.
private struct Review {
    typealias Reason = AutoReview.Reason
    typealias Word = ShellScript.Word

    let rules: AutoReview
    /// The folders the line may be in: the one it starts in, and those it moves to.
    var folders: [String]
    /// The variables the line set, each with its text where the line says it.
    var variables: [String: String?] = [:]
    /// The folders outside the project's the user let it work in.
    let allowed: [String]

    private var auto: Bool { rules.level == .auto }

    // MARK: Words

    /// The text of `word`, where the line says all of it.
    func text(_ word: Word) -> String? {
        var text = ""
        for part in word.parts {
            switch part {
            case .text(let piece): text += piece
            case .variable(let name):
                guard let value = value(of: name) else { return nil }
                text += value
            // Arithmetic comes to a number, whichever: digits, which change no path and no program.
            case .number: text += "0"
            case .output, .given: return nil
            }
        }
        return text
    }

    private func value(of name: String) -> String? {
        if let set = variables[name] { return set }
        switch name {
        case "HOME": return rules.home
        case "PWD": return folders.count == 1 ? folders[0] : nil
        default: return nil
        }
    }

    /// Why what `word` holds needs the user: a command whose output it takes, or a variable the line
    /// never set, which may hold a key.
    mutating func concern(holding word: Word) -> String? {
        for part in word.parts {
            switch part {
            case .output(let script):
                // On its own, as the shell runs it: where it moves and what it sets stays in it.
                var inner = self
                if let concern = inner.concern(steps: script.steps) { return concern }
            case .variable(let name):
                if variables[name] == nil, !AutoReview.facts.contains(name) { return AutoReview.keyed(name) ? Reason.keys : Reason.unreadable }
            case .number(let names):
                for name in names {
                    guard let set = variables[name] else { return Reason.unreadable }
                    // bash takes a value as arithmetic of its own, commands in it and all.
                    if set == nil, !rules.zsh { return Reason.unreadable }
                }
            case .text, .given: break
            }
        }
        return nil
    }

    /// Why what `word` may name needs the user: a file or a folder that is private.
    func concern(naming word: Word) -> String? {
        guard let text = text(word) else { return nil }
        if word.braces, text.contains("..") || text.contains("~") || text.contains("{/") || text.contains(",/") { return Reason.unreadable }
        for path in paths(in: text, option: text.hasPrefix("-")) {
            if let concern = concern(reading: path) { return concern }
        }
        return nil
    }

    /// The paths an argument may name: itself, and what it sets an option to (--out=/tmp/x, -I/usr/include).
    private func paths(in text: String, option: Bool) -> [String] {
        var paths = option ? [] : [text]
        let equals = text.firstIndex(of: "="), start = text.firstIndex { "/~.".contains($0) }
        if let equals { paths.append(String(text[text.index(after: equals)...])) }
        if option, let start, equals.map({ start < $0 }) ?? true { paths.append(String(text[start...])) }
        // Lists of folders, as a:/b, and addresses, which lead outside as well.
        if text.contains(":/") || text.contains(":~") || text.contains(":..") {
            paths += paths.flatMap { $0.split(separator: ":").map(String.init) }
        }
        return paths.filter { !$0.isEmpty }
    }

    // MARK: Paths

    /// Where `path` may be, from each folder the line may be in.
    private func places(_ path: String) -> [String] {
        let path = rules.expanded(path)
        return path.hasPrefix("/") ? [path] : folders.map { $0 + "/" + path }
    }

    /// A pattern such as .* matches the folder above too.
    private func matchesAbove(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasPrefix(".") && $0.contains { "*?[".contains($0) } }
    }

    /// Why looking at `path` needs the user; nil where it doesn't, as for most of the Mac.
    func concern(reading path: String) -> String? {
        if matchesAbove(path) { return Reason.unreadable }
        // Text that is no path names nothing: only what has a folder in it, or is there, is looked up.
        guard path.contains("/") || path.hasPrefix("~") || path.hasPrefix(".") || places(path).contains(where: FileManager.default.fileExists)
        else { return nil }
        return places(path).lazy.compactMap { rules.concern(looking: AutoReview.real($0) ?? $0, written: path) }.first
    }

    /// Why making or changing `path` needs the user.
    func concern(writing path: String) -> String? {
        if ["/dev/null", "/dev/stdin", "/dev/stdout", "/dev/stderr", "/dev/tty"].contains(path) { return nil }
        if matchesAbove(path) { return Reason.unreadable }
        for place in places(path) {
            // Its ".." as the disk has them, not as written: after a link, they lead from where it points.
            guard let real = AutoReview.real(place) else { return Reason.outside }
            if let concern = rules.concern(changing: real, written: path, allowed: allowed) { return concern }
        }
        return nil
    }

    /// Why `word`, which names a file the command makes or changes, needs the user.
    private func concern(target word: Word) -> String? {
        guard let text = text(word) else { return Reason.unreadable }
        if word.braces, text.contains("..") || text.contains("~") || text.contains("{/") || text.contains(",/") { return Reason.unreadable }
        return paths(in: text, option: text.hasPrefix("-")).lazy.compactMap { concern(writing: $0) }.first
    }

    private func concern(targets words: [Word]) -> String? {
        words.lazy.compactMap { concern(target: $0) }.first
    }

    private mutating func concern(_ redirections: [ShellScript.Redirection]) -> String? {
        for redirection in redirections {
            if let target = redirection.target, let concern = concern(holding: target) { return concern }
            if case .document(let document) = redirection.kind, let concern = concern(holding: document.text) { return concern }
            guard let target = redirection.target else { continue }
            if redirection.writes, let concern = concern(target: target) { return concern }
            if redirection.kind == .read, let concern = concern(naming: target) { return concern }
        }
        return nil
    }

    // MARK: Steps

    mutating func concern(steps: [ShellScript.Step]) -> String? {
        for step in steps {
            switch step {
            case .command(let command):
                if let concern = concern(command) { return concern }
            case .group(let steps, let apart, let redirections):
                if let concern = concern(redirections) { return concern }
                if apart {
                    var inner = self
                    if let concern = inner.concern(steps: steps) { return concern }
                } else if let concern = concern(steps: steps) {
                    return concern
                }
            case .each(let name, let values, let body, let redirections):
                if AutoReview.acts(name) { return Reason.unreadable }
                for value in values { if let concern = concern(holding: value) ?? concern(naming: value) { return concern } }
                if let concern = concern(redirections) { return concern }
                variables[name] = .some(nil)
                if let concern = concern(steps: body) { return concern }
            case .branches(let parts, let redirections):
                if let concern = concern(redirections) { return concern }
                for part in parts { if let concern = concern(steps: part) { return concern } }
            case .test(let words):
                for word in words { if let concern = concern(holding: word) { return concern } }
            }
        }
        return nil
    }

    private mutating func concern(_ command: ShellScript.Command) -> String? {
        for word in command.sets + command.words { if let concern = concern(holding: word) { return concern } }
        if let concern = concern(command.redirections) { return concern }
        guard !command.words.isEmpty else {
            // Variables of the shell's own, for the commands that follow.
            for word in command.sets { if let concern = set(word) { return concern } }
            return nil
        }
        // Set before a command's name, they are that command's alone, and change what it does.
        for word in command.sets {
            guard let name = word.sets, AutoReview.settings.contains(name), text(word.value) != nil else {
                // What the command is says more than that it was given something, where it asks anyway.
                var apart = self
                let own = apart.concern(words: command.words, of: command)
                return own.map { $0.isEmpty ? Reason.unreadable : $0 } ?? Reason.unreadable
            }
            if auto, let concern = concern(target: word) { return concern }
        }
        return concern(words: command.words, of: command)
    }

    /// Takes a variable the line sets for itself, NAME=VALUE; why it needs the user, where it is
    /// one the shell or a tool acts on.
    private mutating func set(_ word: Word) -> String? {
        guard let name = word.sets else { return Reason.unreadable }
        if AutoReview.acts(name), !AutoReview.settings.contains(name) { return Reason.unreadable }
        if let concern = concern(naming: word.value) { return concern }
        variables[name] = .some(text(word.value))
        return nil
    }

    // MARK: Commands

    private mutating func concern(words: [Word], of command: ShellScript.Command) -> String? {
        var words = words[...]
        // Words that run the command after them as it is.
        while let first = words.first, let name = first.literal, !first.quoted {
            if ["nohup", "builtin", "noglob", "exec", "nice"].contains(name) {
                words.removeFirst()
            } else if name == "command" {
                // command -v NAME says where NAME is.
                if words.dropFirst().first?.literal.map({ $0 == "-v" || $0 == "-V" }) == true { return nil }
                words.removeFirst()
            } else {
                break
            }
        }
        guard let first = words.first else { return nil }
        // By what the line set it to, where a variable names it.
        guard var name = text(first), !name.hasPrefix("-"), !name.isEmpty else { return Reason.unreadable }
        let arguments = Array(words.dropFirst())
        if name.contains("/") {
            let directory = (name as NSString).deletingLastPathComponent
            guard ["/bin", "/usr/bin", "/usr/local/bin", "/opt/homebrew/bin", "/sbin", "/usr/sbin"].contains(directory) else {
                // A program of the project's own; one from elsewhere is none it knows.
                if let concern = concern(target: first) {
                    return concern == Reason.outside ? Reason.unknown((name as NSString).lastPathComponent) : concern
                }
                if let concern = concern(targets: arguments) { return concern }
                return auto ? nil : Reason.runs
            }
            name = (name as NSString).lastPathComponent
        }
        if name.wholeMatch(of: /python[0-9.]*/) != nil { name = "python" }
        if name.wholeMatch(of: /pip[0-9.]*/) != nil { name = "pip" }
        let texts = arguments.map { text($0) }

        if AutoReview.deleting.contains(name) { return Reason.deletes }
        // What its words name may be private, whatever it does with them; but a pattern, a
        // program or a message is text.
        var worded: Set<Int> = []
        let positional = texts.firstIndex { $0.map { !$0.hasPrefix("-") } ?? true }
        if AutoReview.searches.contains(name), let positional,
           !texts.contains(where: { $0.map { $0.wholeMatch(of: /-[A-Za-z]*[ef].*|--regexp.*|--expression.*|--file.*|--from-file.*|--files/) != nil } ?? false }) {
            worded.insert(positional)
        }
        if name == "git" {
            // What git is asked to do, and a commit's message.
            if let positional { worded.insert(positional) }
            for (index, word) in texts.enumerated() where word == "--message" || word?.wholeMatch(of: /-[a-z]*m/) != nil { worded.insert(index + 1) }
        }
        for (index, word) in arguments.enumerated() where !worded.contains(index) {
            if let concern = concern(naming: word) { return concern }
        }
        if AutoReview.administrating.contains(name) { return Reason.administrator }
        if AutoReview.online.contains(name) { return Reason.online }
        if AutoReview.showingKeys.contains(name) { return Reason.keys }
        if let refused = AutoReview.refused[name], texts.contains(where: { text in text.map { text in refused.contains { text.hasPrefix($0) } } ?? false }) {
            return Reason.unreadable
        }
        switch name {
        case "cd", "pushd": return move(arguments)
        case "popd": return nil
        case "set":
            return texts.allSatisfy { $0?.wholeMatch(of: /[-+][a-z]+|pipefail|errexit|nounset/) != nil } ? nil : Reason.unreadable
        case "export", "local", "declare", "typeset", "readonly":
            for word in arguments { if let concern = declare(word, exported: name == "export") { return concern } }
            return nil
        case "unset":
            for case let name? in texts where AutoReview.acts(name) || name.hasPrefix("-") { return Reason.unreadable }
            return texts.contains(nil) ? Reason.unreadable : nil
        case "read":
            // What it reads is no text the line says.
            for case let name? in texts where !name.hasPrefix("-") {
                if AutoReview.acts(name) { return Reason.unreadable }
                variables[name] = .some(nil)
            }
            return texts.contains(nil) ? Reason.unreadable : nil
        case "env":
            return environment(arguments, of: command)
        case "xargs":
            return supplied(arguments, of: command)
        case "xcrun":
            return developer(arguments, of: command)
        case "timeout", "gtimeout":
            guard let duration = texts.first ?? nil, duration.wholeMatch(of: /[0-9.]+[smhd]?/) != nil, arguments.count > 1 else { return Reason.unreadable }
            return concern(words: Array(arguments.dropFirst()), of: command)
        case "git": return concern(git: arguments)
        case "find": return concern(find: arguments, of: command)
        case "sed": return concern(sed: arguments)
        case "date":
            return texts.allSatisfy { $0.map { $0.hasPrefix("+") || $0.hasPrefix("-") } ?? false } || arguments.isEmpty ? nil : Reason.unreadable
        case "hostname": return arguments.isEmpty ? nil : Reason.unreadable
        case "sysctl": return texts.contains { $0?.contains("=") ?? true } ? Reason.unreadable : nil
        case "defaults":
            return ["read", "read-type", "domains"].contains(texts.first ?? nil) ? nil : Reason.unknown("defaults \((texts.first ?? nil) ?? "")")
        case "plutil":
            guard ["-p", "-lint"].contains(texts.first ?? nil) else { return Reason.unknown("plutil \((texts.first ?? nil) ?? "")") }
            return texts.dropFirst().contains { $0.map { $0.hasPrefix("-") && $0 != "--" && $0 != "-s" } ?? true } ? Reason.unreadable : nil
        case "codesign":
            let shows = texts.contains { $0.map { ["-d", "-dv", "-dvv", "-dvvv", "--display", "-v", "-vv", "--verify"].contains($0) } ?? false }
            return shows && !texts.contains { $0.map { ["-s", "--sign", "-f", "--force", "--remove-signature"].contains($0) } ?? true } ? nil : Reason.unknown("codesign")
        case "lipo":
            return texts.contains { $0.map { ["-create", "-extract", "-remove", "-replace", "-thin", "-output", "-o"].contains($0) } ?? true }
                ? Reason.unknown("lipo") : nil
        case "tar":
            // Listing what an archive holds, and nothing else.
            guard let mode = texts.first ?? nil, mode.wholeMatch(of: /-?[a-zA-Z]*t[a-zA-Z]*/) != nil, !mode.contains(/[xcruAd]/) else { return Reason.unknown("tar") }
            let known = texts.dropFirst().allSatisfy { $0.map { !$0.hasPrefix("-") || $0.wholeMatch(of: /-[tvfzjJ]+|--list|--file|--gzip|--bzip2|--xz|--verbose/) != nil } ?? false }
            return known ? nil : Reason.unreadable
        case "unzip":
            return ["-l", "-Z", "-t", "-v", "-lv"].contains(texts.first ?? nil) ? nil : Reason.unknown("unzip")
        case "uniq", "xxd":
            // Its second file is written.
            let files = arguments.filter { text($0).map { !$0.hasPrefix("-") } ?? true }
            return files.count > 1 ? concern(target: files[1]) : nil
        default: break
        }
        if AutoReview.texts.contains(name) { return nil }
        if AutoReview.searches.contains(name) { return concern(search: name, arguments) }
        if AutoReview.delimited.contains(name) || AutoReview.looking.contains(name) { return nil }
        if AutoReview.changing.contains(name) { return concern(change: name, arguments) }
        if texts.contains(nil) { return Reason.unreadable }
        return concern(tool: name, arguments, of: command)
    }

    /// `cd` and `pushd`: the folder the line is in from here, which may be anywhere it only looks.
    private mutating func move(_ arguments: [Word]) -> String? {
        let named = arguments.filter { text($0) != "--" }
        guard named.count == 1, let target = text(named[0]), !target.contains(where: { "*?[{".contains($0) }), target != "-", folders.count < 16 else {
            return Reason.unreadable
        }
        // It may fail, and the line go on where it was.
        folders += places(target)
        return nil
    }

    /// `export NAME=VALUE` and its like: a variable of the shell's, which `exported` gives to what runs after.
    private mutating func declare(_ word: Word, exported: Bool) -> String? {
        guard let text = text(word), !text.hasPrefix("-") else { return Reason.unreadable }
        let name = String(text.prefix { $0 != "=" })
        guard name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil else { return Reason.unreadable }
        if AutoReview.settings.contains(name) {
            variables[name] = .some(text.contains("=") ? String(text.dropFirst(name.count + 1)) : nil)
            return nil
        }
        if exported || AutoReview.acts(name) { return Reason.unreadable }
        variables[name] = .some(text.contains("=") ? String(text.dropFirst(name.count + 1)) : nil)
        return nil
    }

    /// `env`: alone it shows what the shell holds, keys among it; with a command, it runs it.
    private mutating func environment(_ arguments: [Word], of command: ShellScript.Command) -> String? {
        var rest = arguments[...]
        while let word = rest.first, let text = text(word), let equals = text.firstIndex(of: "="), !text.hasPrefix("-") {
            guard AutoReview.settings.contains(String(text[..<equals])) else { return Reason.unreadable }
            rest.removeFirst()
        }
        guard !rest.isEmpty else { return Reason.keys }
        guard text(rest[rest.startIndex])?.hasPrefix("-") == false else { return Reason.unreadable }
        return concern(words: Array(rest), of: command)
    }

    /// `xargs`: a command given more words than the line says, which may only look.
    private mutating func supplied(_ arguments: [Word], of command: ShellScript.Command) -> String? {
        var rest = arguments[...]
        while let word = rest.first, let option = text(word), option.hasPrefix("-") {
            guard option.wholeMatch(of: /-[0rtx]+|-[nLPsE][0-9A-Za-z]*|-[IJ].*|--null|--no-run-if-empty/) != nil else { return Reason.unreadable }
            rest.removeFirst()
            // The option's value, where it stands apart.
            if ["-n", "-L", "-P", "-s", "-I", "-J", "-E"].contains(option), !rest.isEmpty { rest.removeFirst() }
        }
        guard let first = rest.first else { return nil }
        // Only a command none of whose options writes, deletes or runs anything: what it is
        // given here may be one, as a file named "-delete" is to find.
        guard let name = text(first), AutoReview.supplied.contains((name as NSString).lastPathComponent) else {
            let named = text(first).map { ($0 as NSString).lastPathComponent }
            if let named, AutoReview.deleting.contains(named) { return Reason.deletes }
            return named.map(Reason.unknown) ?? Reason.unreadable
        }
        return concern(words: Array(rest), of: command)
    }

    /// Whether the command `name` only looks at what it is given.
    private func looks(_ name: String) -> Bool {
        let name = (name as NSString).lastPathComponent
        return AutoReview.texts.contains(name) || AutoReview.looking.contains(name) || AutoReview.delimited.contains(name)
            || ["grep", "egrep", "fgrep", "rg", "ag", "jq"].contains(name)
    }

    /// `xcrun`: a developer tool by its name, or where one and its files are.
    private mutating func developer(_ arguments: [Word], of command: ShellScript.Command) -> String? {
        var rest = arguments[...]
        var asked = false
        while let word = rest.first, let option = text(word), option.hasPrefix("-") {
            rest.removeFirst()
            switch option {
            case "--sdk", "--toolchain": if !rest.isEmpty { rest.removeFirst() }
            case "--find", "-f", "--show-sdk-path", "--show-sdk-version", "--show-sdk-platform-path", "--show-toolchain-path", "--version": asked = true
            default: return Reason.unreadable
            }
        }
        if asked || rest.isEmpty { return asked ? nil : Reason.unreadable }
        return concern(words: Array(rest), of: command)
    }

    // MARK: Git

    private func concern(git arguments: [Word]) -> String? {
        var arguments = arguments[...]
        while let first = arguments.first, let text = text(first), ["--no-pager", "-P"].contains(text) { arguments.removeFirst() }
        guard let first = arguments.popFirst() else { return nil }
        guard let subcommand = text(first) else { return Reason.unreadable }
        let texts = arguments.map { text($0) }
        if texts.contains(nil), subcommand != "commit" { return Reason.unreadable }
        let flags = texts.compactMap { $0 }.filter { $0.hasPrefix("-") }
        // A folder laid out as git's own, which git would take its settings from, a command of theirs among them.
        if folders.contains(where: Self.holdsGitFiles) { return Reason.gitFiles }
        var writes = false
        switch subcommand {
        case "status", "diff", "log", "show", "blame", "ls-files", "ls-tree", "rev-parse", "rev-list", "describe", "grep", "shortlog",
             "merge-base", "--version", "version", "cat-file", "for-each-ref", "name-rev", "show-ref", "count-objects", "whatchanged",
             "diff-tree", "var":
            break
        case "branch":
            if flags.contains(where: { !["-a", "-r", "-v", "-vv", "--list", "--show-current", "--all"].contains($0) }) { return Reason.gitWork }
            writes = texts.contains { $0?.hasPrefix("-") == false }
        case "tag":
            if !arguments.isEmpty, flags != ["-l"], flags != ["--list"] { return Reason.gitWork }
        case "remote":
            if !(arguments.isEmpty || texts == ["-v"] || texts.first == "get-url") { return Reason.gitWork }
        case "config":
            if !(flags.first.map { ["--get", "--get-all", "--list", "-l", "--get-regexp"].contains($0) } ?? false) { return Reason.gitWork }
        case "stash":
            if !["list", "show"].contains(texts.first ?? nil) { return Reason.gitWork }
        case "worktree":
            if texts != ["list"] { return Reason.gitWork }
        case "add", "init", "mv":
            writes = true
        case "checkout", "switch":
            guard flags == [subcommand == "switch" ? "-c" : "-b"], arguments.count == 2 else { return Reason.gitWork }
            writes = true
        case "commit":
            if flags.contains(where: { $0.hasPrefix("--am") || $0.hasPrefix("--fix") }) { return Reason.gitWork }
            // The message is text.
            var kept: [Word] = [], message = false
            for word in arguments {
                let text = text(word)
                if !message, text == nil { return Reason.unreadable }
                if !message { kept.append(word) }
                message = text == "--message" || text?.wholeMatch(of: /-[a-z]*m/) != nil
            }
            arguments = kept[...]
            writes = true
        case "clone", "fetch", "pull", "ls-remote", "submodule": return Reason.online
        default: return Reason.gitWork
        }
        if writes {
            if !auto { return Reason.runs }
            return concern(targets: Array(arguments))
        }
        return nil
    }

    /// Whether `folder`, or one over it up to the one with its .git, is laid out as a git
    /// directory itself: there git reads a config the agent may have written.
    private static func holdsGitFiles(_ folder: String) -> Bool {
        var folder = folder
        let manager = FileManager.default
        for _ in 0..<64 {
            if ["HEAD", "objects", "refs"].allSatisfy({ manager.fileExists(atPath: folder + "/" + $0) }) { return true }
            if manager.fileExists(atPath: folder + "/.git") || folder == "/" || folder.isEmpty { return false }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    // MARK: Looking

    /// A search or a filter: its first word is its pattern or program, not a file, unless an
    /// option gives that instead.
    private func concern(search name: String, _ arguments: [Word]) -> String? {
        let texts = arguments.map { text($0) }
        let known = texts.compactMap { $0 }
        if name == "awk" {
            if known.contains(where: { $0.contains(/system|getline|ENVIRON|[|>]/) }) || texts.contains(nil) { return Reason.unreadable }
            // Its program in the line itself, and no option but a separator's or a variable's: a
            // program from a file, or an extension, is none it reads.
            if known.contains(where: { $0.hasPrefix("-") && $0.wholeMatch(of: /-F.*|-v|--/) == nil }) { return Reason.unreadable }
        }
        if ["jq", "yq"].contains(name) {
            if known.contains(where: { $0.contains(/\benv\b|\$ENV|\bload|input_filename/) }) { return Reason.keys }
            if name == "yq", known.contains(where: { $0.wholeMatch(of: /-[A-Za-z]*i[A-Za-z]*|--inplace.*|--in-place.*/) != nil }) { return Reason.unreadable }
        }
        // A search of every file under a folder that holds what is private.
        let every = ["rg", "ag"].contains(name) || known.contains { $0.wholeMatch(of: /-[A-Za-z]*[rR][A-Za-z]*|--recursive|--dereference-recursive/) != nil }
        if every, !["sed", "awk", "jq", "yq"].contains(name) {
            for path in known where !path.hasPrefix("-") {
                if places(path).contains(where: { rules.isBroad(AutoReview.real($0) ?? $0) }) { return Reason.secrets }
            }
        }
        return nil
    }

    /// `sed`: a program that prints is a filter; one that writes, reads or runs is not, and with
    /// -i it changes the files it is given.
    private func concern(sed arguments: [Word]) -> String? {
        let texts = arguments.map { text($0) }
        guard !texts.contains(nil) else { return Reason.unreadable }
        let known = texts.compactMap { $0 }
        // A sed program's own reads and writes of files, and the commands it runs.
        if known.contains(where: { $0.contains(/(^|[;{}\/0-9$\s])[gpIi0-9]*[wWrRe](\s+\S|[~\/.]|$)/) }) { return Reason.unreadable }
        // A program from a file is none it reads.
        if known.contains(where: { $0.wholeMatch(of: /-[A-Za-z]*f.*|--file.*/) != nil }) { return Reason.unreadable }
        // -i, and BSD's -I, change the files in place.
        guard known.contains(where: { $0.wholeMatch(of: /-[A-Za-z]*[iI].*|--in-place.*/) != nil }) else { return nil }
        // In place: its files change. Its program, and what -i is given, are no files.
        var files = arguments.filter { text($0).map { !$0.hasPrefix("-") } ?? true }
        let given = known.contains { $0.hasPrefix("-e") || $0.hasPrefix("--expression") || $0.hasPrefix("-f") }
        if let suffix = files.first, text(suffix) == "" { files.removeFirst() }
        if !given, !files.isEmpty { files.removeFirst() }
        return concern(targets: files)
    }

    /// `find`: it names files; with -exec it gives them to a command, which may only look.
    private mutating func concern(find arguments: [Word], of command: ShellScript.Command) -> String? {
        let texts = arguments.map { text($0) }
        if texts.contains("-delete") { return Reason.deletes }
        var index = 0
        var reads = false
        while index < arguments.count {
            guard let option = texts[index], ["-exec", "-execdir"].contains(option) else {
                index += 1
                continue
            }
            var run: [Word] = []
            index += 1
            while index < arguments.count, let word = texts[index], word != ";", word != "+" {
                run.append(arguments[index])
                index += 1
            }
            guard let first = run.first, let name = text(first), looks(name) else {
                let named = run.first.flatMap { text($0) }.map { ($0 as NSString).lastPathComponent }
                if let named, AutoReview.deleting.contains(named) { return Reason.deletes }
                return Reason.unreadable
            }
            if let concern = concern(words: run, of: command) { return concern }
            reads = reads || !["ls", "stat", "file", "wc", "echo", "basename", "dirname", "du"].contains((name as NSString).lastPathComponent)
        }
        // Every file under a folder that holds what is private, read.
        if reads {
            for case let path? in texts.prefix(while: { $0?.hasPrefix("-") == false }) {
                if places(path).contains(where: { rules.isBroad(AutoReview.real($0) ?? $0) }) { return Reason.secrets }
            }
        }
        return nil
    }

    // MARK: Changing

    /// A command that makes or changes the files it is given: those have to be the project's.
    private func concern(change name: String, _ arguments: [Word]) -> String? {
        let files = arguments.filter { text($0).map { !$0.hasPrefix("-") } ?? true }
        switch name {
        // What it copies is only looked at.
        case "cp": return files.last.flatMap { concern(target: $0) }
        default: return concern(targets: files)
        }
    }

    // MARK: Tools

    /// A tool, a script or an interpreter: Auto runs a project's own, and Accept Edits asks.
    private mutating func concern(tool name: String, _ arguments: [Word], of command: ShellScript.Command) -> String? {
        let texts = arguments.compactMap { text($0) }
        // Which version it is.
        let asksVersion = texts.count == 1 && ["--version", "-V", "-v", "--help", "version"].contains(texts[0])
        let known = AutoReview.tools.contains(name) || AutoReview.subcommands[name] != nil || AutoReview.interpreters[name] != nil
            || ["make", "rake"].contains(name)
        if asksVersion, known { return nil }
        // A shell given its commands in a word: they are read as the line's own.
        if ["bash", "sh", "zsh"].contains(name), let code = inline(texts, option: "c") {
            guard let script = ShellScript(code) else { return Reason.unreadable }
            var inner = self
            return inner.concern(steps: script.steps)
        }
        if name == "python", auto, let concern = concern(python: arguments, texts, of: command) { return concern.isEmpty ? nil : concern }
        guard auto else {
            // A reason where there is one to give; else the question alone.
            if let inline = AutoReview.interpreters[name], texts.contains(where: { text in inline.contains(where: text.hasPrefix) }) { return Reason.runs }
            if AutoReview.installers.contains(name), let known = AutoReview.subcommands[name], !known.contains(texts.first ?? "") { return Reason.online }
            return Reason.runs
        }
        if AutoReview.tools.contains(name) { return concern(targets: arguments) }
        if name == "make" || name == "rake" {
            for text in texts where text.contains("=") {
                if text.wholeMatch(of: /[A-Za-z_]+=[\w.+-]*/) == nil { return Reason.unreadable }
            }
            return concern(tasks: texts) ?? concern(targets: arguments)
        }
        let subcommand = texts.first ?? ""
        if let known = AutoReview.subcommands[name], known.contains(subcommand) {
            let rest = Array(arguments.dropFirst())
            // These run the command that follows.
            if ["uv run", "poetry run", "pipenv run", "pnpm exec", "bundle exec"].contains("\(name) \(subcommand)") {
                if let script = rest.first.flatMap({ text($0) }), script.hasSuffix(".py") { return concern(targets: rest) }
                return rest.isEmpty ? Reason.unreadable : concern(words: rest, of: command)
            }
            if ["run", "run-script", "task"].contains(subcommand), let task = texts.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                if let concern = concern(tasks: [task]) { return concern }
                // Code fetched to be run: example.com/tool@latest, npm:tool.
                if ["go", "deno"].contains(name), task.contains("@") || task.contains(":") { return Reason.online }
            }
            return concern(targets: rest)
        }
        // bun and swift are tools and interpreters: `bun tool.ts`, but not `bun add`.
        if let inline = AutoReview.interpreters[name], AutoReview.subcommands[name] == nil || subcommand.contains(".") {
            return concern(interpreter: name, inline: inline, arguments, texts, of: command)
        }
        if AutoReview.subcommands[name] != nil { return AutoReview.installers.contains(name) ? Reason.online : Reason.unknown("\(name) \(subcommand)") }
        return Reason.unknown(name)
    }

    /// The code a shell or an interpreter is given after -c, or its like, where that is all it is
    /// given: `texts` are its words.
    private func inline(_ texts: [String], option: Character) -> String? {
        guard let index = texts.firstIndex(where: { $0.wholeMatch(of: /-[a-zA-Z]+/) != nil && $0.last == option }), index + 1 < texts.count,
              texts[..<index].allSatisfy({ $0.wholeMatch(of: /-[a-zA-Z]+/) != nil && !$0.contains("s") && !$0.contains("i") }) else { return nil }
        return texts[index + 1]
    }

    /// Python given its code in the command itself, or on its input: code that only reads and
    /// prints runs. Nil where the command gives no code, to be read as any other; empty for code
    /// that may run.
    private func concern(python arguments: [Word], _ texts: [String], of command: ShellScript.Command) -> String? {
        var code: String?
        var given: ArraySlice<Word> = []
        if let found = inline(texts, option: "c") {
            code = found
            given = arguments.dropFirst((texts.firstIndex(of: found) ?? 0) + 1)
        } else if texts.first == "-" || texts.isEmpty, !command.piped, let input = command.input {
            // From a here-document; one the shell fills in says nothing certain.
            guard let found = text(input) else { return Reason.unreadable }
            code = found
            given = arguments.dropFirst()
        }
        guard let code else { return nil }
        // Run with another's modules, it isn't the code it reads.
        if command.sets.contains(where: { $0.sets?.hasPrefix("PYTHON") == true && !["PYTHONUNBUFFERED", "PYTHONDONTWRITEBYTECODE"].contains($0.sets ?? "") }) {
            return Reason.unreadable
        }
        if let concern = PythonReview.concern(code, in: folders) { return concern }
        return given.lazy.compactMap { self.text($0) == nil ? Reason.unreadable : nil }.first ?? ""
    }

    /// The scripts of a project named for what leaves this Mac or installs on it.
    private func concern(tasks names: [String]) -> String? {
        names.contains { $0.lowercased().contains(/deploy|publish|release|install|upload|push/) } ? Reason.publishes : nil
    }

    /// A language's interpreter, which runs a file of the project's, not code given in the
    /// command or on its input, which could be anything.
    private func concern(interpreter name: String, inline: [String], _ arguments: [Word], _ texts: [String], of command: ShellScript.Command) -> String? {
        for text in texts {
            if text == "-" || inline.contains(where: text.hasPrefix) { return Reason.unreadable }
            // Short options run together, as in bash -lc.
            if text.hasPrefix("-"), !text.hasPrefix("--"), inline.contains(where: { $0.count == 2 && text.contains($0.last!) }) { return Reason.unreadable }
        }
        if name == "python", let option = texts.firstIndex(where: { $0.wholeMatch(of: /-[A-Za-z]*m.*/) != nil }) {
            guard texts[option] == "-m" else { return Reason.unreadable }
            return concern(targets: Array(arguments[..<option])) ?? concern(module: Array(arguments[(option + 1)...]), Array(texts[(option + 1)...]), of: command)
        }
        // The file it runs; an option's value that isn't one, as in -W ignore, leaves what runs unsaid.
        let script = texts.first { !$0.hasPrefix("-") }
        guard script?.contains(/[.\/]/) == true || name == "node" && texts.contains("--test") else { return Reason.unreadable }
        return concern(targets: arguments)
    }

    /// `python -m` with a module: a known one, or one of the project's own.
    private func concern(module arguments: [Word], _ texts: [String], of command: ShellScript.Command) -> String? {
        guard let module = texts.first else { return Reason.unreadable }
        let rest = Array(arguments.dropFirst())
        if module == "pip" {
            let subcommand = texts.dropFirst().first ?? ""
            return AutoReview.subcommands["pip"]?.contains(subcommand) == true ? concern(targets: Array(rest.dropFirst())) : Reason.online
        }
        let known = ["pytest", "unittest", "json.tool", "mypy", "black", "ruff", "flake8", "isort", "pylint", "py_compile",
                     "compileall", "doctest", "timeit", "coverage", "venv"]
        if !known.contains(module) {
            guard let top = module.split(separator: ".").first.map(String.init), top.wholeMatch(of: /\w+/) != nil,
                  [top, "\(top).py", "src/\(top)"].contains(where: { FileManager.default.fileExists(atPath: "\(rules.folder)/\($0)") })
            else { return Reason.unknown("python -m \(module)") }
        }
        return concern(targets: rest)
    }
}

/// Python code given in a command, read for what it could do: code that only reads files and
/// prints runs unasked in Auto. It is a check of what the code names, not of what it does: what it
/// may import, call and open is a short list, and anything else asks. A name counts wherever it
/// stands, in a string or a comment too, since what code holds, it may run.
enum PythonReview {
    /// The modules that compute, and read what they are given: none of them runs a program, goes
    /// online or writes a file on its own.
    static let modules: Set = [
        "struct", "re", "json", "math", "cmath", "collections", "itertools", "functools", "operator", "binascii", "hashlib", "hmac", "base64",
        "zlib", "datetime", "time", "calendar", "string", "textwrap", "statistics", "random", "decimal", "fractions", "numbers", "enum",
        "dataclasses", "typing", "abc", "copy", "pprint", "heapq", "bisect", "array", "unicodedata", "difflib", "html", "uuid", "fnmatch",
        "glob", "csv", "plistlib", "tomllib", "io", "os", "sys", "stat", "errno", "contextlib", "traceback", "ipaddress", "shlex", "urllib",
    ]
    /// What of `os`, `sys` and `io` only looks.
    private static let parts: [String: Set<String>] = [
        "os": ["path", "listdir", "walk", "scandir", "stat", "lstat", "getcwd", "sep", "linesep", "fspath", "readlink", "access", "cpu_count",
               "getpid", "uname", "R_OK", "F_OK", "X_OK", "W_OK", "SEEK_SET", "SEEK_CUR", "SEEK_END"],
        "sys": ["argv", "stdout", "stderr", "stdin", "exit", "byteorder", "maxsize", "version", "version_info", "platform", "getsizeof",
                "float_info", "maxunicode"],
        "io": ["BytesIO", "StringIO", "SEEK_SET", "SEEK_CUR", "SEEK_END", "DEFAULT_BUFFER_SIZE"],
    ]
    /// Names that run code, reach what isn't named, or lead outside this list.
    private static let refused: Set = [
        "eval", "exec", "getattr", "setattr", "delattr", "globals", "locals", "vars", "breakpoint", "help", "builtins", "importlib", "subprocess",
        "shutil", "socket", "ctypes", "pickle", "marshal", "shelve", "runpy", "pty", "posix", "multiprocessing", "tempfile", "webbrowser",
        "pathlib", "sqlite3", "mmap", "fcntl", "asyncio", "urlopen", "urlretrieve", "GzipFile", "BZ2File", "LZMAFile", "FileIO", "codecs",
        "zipfile", "tarfile", "inspect", "pydoc", "ensurepip",
    ]
    /// What names a place that is private, as code writes it.
    private static let privateNames = [".ssh", ".aws/", ".gnupg", ".netrc", "keychains", "/.env", "'.env", "\".env", "id_rsa", "id_ed25519",
                                       ".git-credentials", "/cookies", ".zsh_history", ".bash_history", "master.passwd", "/etc/passwd"]

    /// A name in the code, with what stands before and after it, spaces aside.
    private struct Name {
        let text: String
        let before: Character?
        let after: Character?
        let start: Int
        /// Where what follows it starts.
        let end: Int
    }

    /// Why `code`, run in one of `folders`, needs the user; nil where it only reads and prints.
    static func concern(_ code: String, in folders: [String]) -> String? {
        let unreadable = AutoReview.Reason.unreadable
        if code.contains("__") { return unreadable }
        let characters = Array(code)
        let names = names(in: characters)
        // What it imports, a statement at a time.
        var imported: Set<String> = []
        /// Where its import statements stand, whose names are modules, not uses of them.
        var importing: [Range<Int>] = []
        var start = 0
        // Comments aside: they are no statements, though the names in them count as any other.
        let spoken = uncommented(characters)
        for end in spoken.indices.filter({ spoken[$0].isNewline || spoken[$0] == ";" }) + [spoken.count] {
            defer { start = end + 1 }
            guard start < end else { continue }
            let statement = String(spoken[start..<end])
            let words = statement.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init)
            guard let first = words.first, first == "import" || first == "from" else {
                // An import later in a statement isn't one it reads.
                if words.contains("import") { return unreadable }
                continue
            }
            importing.append(start..<end)
            var named: [String] = []
            if first == "from" {
                guard words.count >= 4, words[2] == "import" else { return unreadable }
                named = [words[1]]
                let taken = words.dropFirst(3).filter { $0 != "(" && $0 != ")" }
                // Of os, sys and io, only what looks; under another name it isn't followed.
                if let allowed = parts[words[1]], !taken.allSatisfy(allowed.contains) { return unreadable }
                if words[1] == "urllib", taken != ["parse"] { return unreadable }
            } else {
                var index = 1
                while index < words.count {
                    named.append(words[index])
                    index += 1
                    if index < words.count, words[index] == "as" {
                        if parts[String(named[named.count - 1].prefix { $0 != "." })] != nil { return unreadable }
                        index += 2
                    }
                }
            }
            for module in named {
                let top = String(module.prefix { $0 != "." })
                guard modules.contains(top), !module.hasPrefix(".") else { return unreadable }
                if top == "urllib", module != "urllib.parse", module != "urllib" { return unreadable }
                imported.insert(top)
            }
        }
        for (index, name) in names.enumerated() {
            if refused.contains(name.text) { return unreadable }
            // What a module keeps to itself is often the system: random._os.
            if name.before == ".", name.text.hasPrefix("_") { return unreadable }
            if name.text == "compile", name.before != "." { return unreadable }
            if let allowed = parts[name.text], !importing.contains(where: { $0.contains(name.start) }) {
                // Only as itself, and only what looks: never handed on, or named again.
                guard name.after == ".", index + 1 < names.count, names[index + 1].before == ".", allowed.contains(names[index + 1].text) else {
                    return unreadable
                }
            }
            if name.text == "open" {
                // Every file opened is only read.
                guard name.before != ".", name.after == "(", let arguments = arguments(of: characters, after: name.end) else { return unreadable }
                var mode = arguments.dropFirst().first { !$0.contains("=") }
                if let keyed = arguments.first(where: { $0.hasPrefix("mode") }) { mode = String(keyed.drop { $0 != "=" }.dropFirst()) }
                if arguments.contains(where: { $0.hasPrefix("opener") || $0.hasPrefix("*") }) { return unreadable }
                let reading = ["'r'", "\"r\"", "'rb'", "\"rb\"", "'rt'", "\"rt\"", "'br'", "\"br\""]
                if let mode, !reading.contains(mode.trimmingCharacters(in: .whitespaces)) { return unreadable }
            }
        }
        // Run from a folder that holds a file named as a module it imports, it would run that file.
        for folder in folders {
            let held = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            if held.contains(where: { file in imported.contains { file == $0 || file.hasPrefix($0 + ".") } }) { return unreadable }
        }
        let lowered = code.lowercased()
        return privateNames.contains(where: lowered.contains) ? AutoReview.Reason.secrets : nil
    }

    /// `characters` with each comment as spaces, so that everything else stays where it was.
    private static func uncommented(_ characters: [Character]) -> [Character] {
        var result = characters
        var quote: [Character]?
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == "\\" {
                    index += 1
                } else if characters[index...].starts(with: open) {
                    index += open.count - 1
                    quote = nil
                } else if open.count == 1, character.isNewline {
                    quote = nil
                }
            } else if character == "'" || character == "\"" {
                let triple = [character, character, character]
                let opened = characters[index...].starts(with: triple) ? triple : [character]
                quote = opened
                index += opened.count - 1
            } else if character == "#" {
                while index < characters.count, !characters[index].isNewline {
                    result[index] = " "
                    index += 1
                }
                continue
            }
            index += 1
        }
        return result
    }

    /// Every name in `characters`, in order, wherever it stands.
    private static func names(in characters: [Character]) -> [Name] {
        func starts(_ character: Character) -> Bool { character.isASCII && (character.isLetter || character == "_") }
        var names: [Name] = []
        var index = 0
        var before: Character?
        while index < characters.count {
            let character = characters[index]
            if starts(character) {
                var end = index
                while end < characters.count, starts(characters[end]) || characters[end].isASCII && characters[end].isNumber { end += 1 }
                var next = end
                while next < characters.count, characters[next] == " " || characters[next] == "\t" { next += 1 }
                names.append(Name(text: String(characters[index..<end]), before: before, after: next < characters.count ? characters[next] : nil,
                                  start: index, end: next))
                before = characters[end - 1]
                index = end
                continue
            }
            if !character.isWhitespace { before = character }
            index += 1
        }
        return names
    }

    /// The arguments of the call whose parenthesis is at `start` in `characters`, split at its
    /// commas; nil where it doesn't close.
    private static func arguments(of characters: [Character], after start: Int) -> [String]? {
        var arguments: [String] = []
        var current = ""
        var depth = 0
        var quote: Character?
        var index = start + 1
        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                current.append(character)
                if character == "\\" {
                    index += 1
                    if index < characters.count { current.append(characters[index]) }
                } else if character == open {
                    quote = nil
                }
            } else if character == "'" || character == "\"" {
                quote = character
                current.append(character)
            } else if "([{".contains(character) {
                depth += 1
                current.append(character)
            } else if ")]}".contains(character) {
                if depth == 0 {
                    let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    return last.isEmpty ? arguments : arguments + [last]
                }
                depth -= 1
                current.append(character)
            } else if character == ",", depth == 0 {
                arguments.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            } else {
                current.append(character)
            }
            index += 1
        }
        return nil
    }
}
