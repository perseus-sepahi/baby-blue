// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation

/// What Auto mode lets the agent do without asking: edits, and commands it knows, that stay inside
/// the project's folder. OpenCode asks the app before every change and command, as in Ask, and this
/// answers those it finds nothing wrong with; the user gets the rest, with why. OpenCode's own rules
/// can't tell them apart: they match a command's words, so `echo hi > ~/.zshrc` is an echo to them.
///
/// It is a check, not a sandbox: a project's own scripts and tests run unasked, and can do what any
/// program of the user's can. So what it doesn't know, or can't read, it asks about.
struct AutoReview: Sendable {
    enum Verdict: Equatable, Sendable {
        case allow
        /// The user decides; why, as a sentence for the card, where there is more to say than what
        /// is asked.
        case ask(String?)
    }

    enum Reason {
        static let deletes = "It deletes files."
        static let online = "It can go online."
        static let outside = "It reaches outside the project’s folder."
        static let secrets = "It touches a file that may hold secrets."
        static let gitFiles = "It touches git’s own files."
        static let gitWork = "It can discard, rewrite or send work in git."
        static let administrator = "It runs as administrator."
        static let publishes = "It can install or publish something."
        static let unreadable = "Auto can’t tell what it would do."
        static let home = "The project’s folder holds your whole home folder."
        static func unknown(_ program: String) -> String { "Auto doesn’t know “\(program)”." }
    }

    /// The project's folder, its links resolved.
    private let folder: String
    /// Whether the folder holds the user's home, where inside the folder says nothing of safe.
    private let holdsHome: Bool
    /// The folders a path may start from: the project's, and those its command moves to.
    private var bases: [String]

    init(folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let path = folder.standardizedFileURL.path
        self.folder = Self.real(path) ?? path
        let home = Self.real(home.standardizedFileURL.path) ?? home.path
        bases = [self.folder]
        holdsHome = self.folder == "/" || home == self.folder || home.hasPrefix(self.folder + "/")
    }

    /// Whether `request` may go ahead, made by a tool given `input`, its arguments as JSON: a
    /// command's whole line is there, and the folder it runs in.
    func verdict(on request: PermissionRequest, input: String?) -> Verdict {
        // The web, connectors, what is outside the folder, and anything new to the app, ask.
        guard ["edit", "write", "shell"].contains(request.action), !request.resources.isEmpty else { return .ask(nil) }
        if holdsHome { return .ask(Reason.home) }
        guard request.action == "shell" else {
            return request.resources.lazy.compactMap(concern(path:)).first.map { .ask($0) } ?? .allow
        }
        let given = input.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        guard let line = given?["command"] as? String else { return .ask(Reason.unreadable) }
        var review = self
        let concern = review.move(through: line, from: given?["workdir"] as? String)
            ?? Self.hidden(in: line, beside: request.resources)
            ?? request.resources.lazy.compactMap { review.concern(command: $0) }.first
        return concern.map { .ask($0) } ?? .allow
    }

    /// Takes the folders `line` runs in, `directory` and those it moves to, as places its paths may
    /// start from; why one needs the user, where one does. OpenCode asks about folders outside by
    /// their names, which a link's doesn't tell.
    private mutating func move(through line: String, from directory: String?) -> String? {
        if let directory, !directory.isEmpty {
            if let concern = concern(path: directory) { return concern }
            bases = [directory.hasPrefix("/") ? directory : folder + "/" + directory]
        }
        for move in line.matches(of: /(?:^|[\s;&|(])(?:cd|chdir|pushd)\s+(?:--\s+)?("[^"]*"|'[^']*'|[^\s;&|()]+)/) {
            let target = move.output.1.trimmingCharacters(in: ["\"", "'"])
            if target.contains(where: { "$`*?[{\\".contains($0) }) || bases.count > 16 { return Reason.unreadable }
            if let concern = concern(path: target) { return concern }
            bases += target.hasPrefix("/") ? [target] : bases.map { $0 + "/" + target }
        }
        return nil
    }

    /// Why what `line` sets needs the user: OpenCode names the commands of a line, `resources`, and
    /// says nothing of a variable set between them, which can change what they run, as PATH does.
    private static func hidden(in line: String, beside resources: [String]) -> String? {
        func set(in text: String) -> [String: Int] {
            text.matches(of: /([A-Za-z_][A-Za-z0-9_]*)\+?=/).reduce(into: [:]) { $0[String($1.output.1), default: 0] += 1 }
        }
        let known = resources.map(set(in:)).reduce(into: [:]) { $0.merge($1, uniquingKeysWith: +) }
        let names = set(in: line).filter { $0.value > known[$0.key, default: 0] }.keys
            + line.matches(of: /(?:for|select)\s+([A-Za-z_][A-Za-z0-9_]*)/).map { String($0.output.1) }
        // A variable of the line's own, as a loop's, is in lower case; but zsh's path is PATH.
        let changes = names.contains { name in
            !settings.contains(name) && (name.contains(where: \.isUppercase) || name.hasSuffix("path") || name.contains("_"))
        }
        return changes || line.contains(/\$\{[^}]*=/) ? Reason.unreadable : nil
    }

    // MARK: Paths

    /// Why touching `path` needs the user; nil where it doesn't.
    private func concern(path: String) -> String? {
        bases.lazy.compactMap { concern(path: path, from: $0) }.first
    }

    private func concern(path: String, from base: String) -> String? {
        if ["/dev/null", "/dev/stdin", "/dev/stdout", "/dev/stderr"].contains(path) { return nil }
        if path.hasPrefix("~") { return Reason.outside }
        let parts = path.split(separator: "/").map { $0.lowercased() }
        // A pattern such as .* matches the folder above too.
        if parts.contains(where: { $0.hasPrefix(".") && $0.contains { "*?[".contains($0) } }) { return Reason.unreadable }
        // Its ".." as the disk has them, not as written: after a link, they lead from where it points.
        guard let real = Self.real(path.hasPrefix("/") ? path : base + "/" + path), real == folder || real.hasPrefix(folder + "/") else {
            return Reason.outside
        }
        // As written, and as it is once links are followed.
        let inside = real.dropFirst(folder.count).split(separator: "/").map { $0.lowercased() }
        for parts in [parts, inside] {
            if parts.contains(".git") { return Reason.gitFiles }
            if let name = parts.last, name == ".env" || name.hasPrefix(".env."),
               ![".example", ".sample", ".template"].contains(where: name.hasSuffix) { return Reason.secrets }
        }
        return nil
    }

    /// `path` with its links resolved, as far as it exists; nil for one through a link to nothing,
    /// which would be made wherever the link points, or up from a folder that doesn't exist.
    private static func real(_ path: String) -> String? {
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

    // MARK: Commands

    /// Why running `command`, one simple command as OpenCode takes a line apart, needs the user;
    /// nil where it doesn't.
    private func concern(command: String) -> String? {
        guard let line = ShellLine(command) else { return Reason.unreadable }
        for target in line.files {
            if target.expands { return Reason.unreadable }
            if let concern = concern(path: target.text) { return concern }
        }
        var words = line.words
        while let word = words.first, let name = word.assigned {
            guard Self.settings.contains(name), !word.expands else { return Reason.unreadable }
            if let concern = concern(argument: word) { return concern }
            words.removeFirst()
        }
        return concern(words: words)
    }

    /// The variables a command may be given before its name: others, as PATH, change what runs.
    private static let settings: Set = ["CI", "DEBUG", "FORCE_COLOR", "LANG", "LC_ALL", "NODE_ENV", "NO_COLOR", "PORT",
                                        "PYTHONDONTWRITEBYTECODE", "PYTHONPATH", "PYTHONUNBUFFERED", "RUST_BACKTRACE", "RUST_LOG", "TZ"]

    private func concern(words: [ShellLine.Word]) -> String? {
        var words = words[...]
        while let first = words.first, ["command", "nohup", "time"].contains(first.text) { words.removeFirst() }
        guard let first = words.first else { return nil }
        if first.expands || first.text.hasPrefix("-") { return Reason.unreadable }
        let arguments = Array(words.dropFirst())
        var name = first.text
        if name.contains("/") {
            let directory = (name as NSString).deletingLastPathComponent
            guard ["/bin", "/usr/bin", "/usr/local/bin", "/opt/homebrew/bin"].contains(directory) else {
                // A program of the project's own.
                return concern(path: name) ?? concern(arguments: arguments)
            }
            name = (name as NSString).lastPathComponent
        }
        if name.wholeMatch(of: /python[0-9.]*/) != nil { name = "python" }
        if name.wholeMatch(of: /pip[0-9.]*/) != nil { name = "pip" }

        if Self.deleting.contains(name) { return Reason.deletes }
        if Self.administrating.contains(name) { return Reason.administrator }
        if Self.online.contains(name) { return Reason.online }
        if let refused = Self.refused[name], let word = arguments.first(where: { word in refused.contains { word.text.hasPrefix($0) } }) {
            return word.text == "-delete" ? Reason.deletes : Reason.unreadable
        }
        // What they are given is text, or only looked at.
        if Self.texts.contains(name) { return nil }
        if name == "set" { return arguments.allSatisfy { $0.text.wholeMatch(of: /[-+][a-z]+|pipefail|errexit|nounset/) != nil } ? nil : Reason.unreadable }
        if name == "git" { return concern(git: arguments) }
        if Self.searches.contains(name) { return concern(search: name, arguments) }
        if Self.delimited.contains(name) { return concern(arguments: arguments.filter { !$0.text.hasPrefix("-") || $0.expands }) }
        if Self.plain.contains(name) { return concern(arguments: arguments) }
        if name == "make" || name == "rake" {
            for word in arguments where word.text.contains("=") {
                if word.text.wholeMatch(of: /[A-Za-z_]+=[\w.+-]*/) == nil { return Reason.unreadable }
            }
            return concern(tasks: arguments) ?? concern(arguments: arguments)
        }
        let subcommand = arguments.first?.text ?? ""
        if let known = Self.subcommands[name], known.contains(subcommand) {
            let rest = Array(arguments.dropFirst())
            // These run the command that follows.
            if ["uv run", "poetry run", "pipenv run", "pnpm exec", "bundle exec"].contains("\(name) \(subcommand)") {
                if let script = rest.first, script.text.hasSuffix(".py"), !script.expands { return concern(arguments: rest) }
                return rest.isEmpty ? Reason.unreadable : concern(words: rest)
            }
            if ["run", "run-script", "task"].contains(subcommand), let task = rest.first(where: { !$0.text.hasPrefix("-") }) {
                if let concern = concern(tasks: [task]) { return concern }
                // Code fetched to be run: example.com/tool@latest, npm:tool.
                if ["go", "deno"].contains(name), task.text.contains("@") || task.text.contains(":") { return Reason.online }
            }
            return concern(arguments: rest)
        }
        // bun and swift are tools and interpreters: `bun tool.ts`, but not `bun add`.
        if let inline = Self.interpreters[name], Self.subcommands[name] == nil || subcommand.contains(".") {
            return concern(interpreter: name, inline: inline, arguments)
        }
        if Self.subcommands[name] != nil { return Self.installers.contains(name) ? Reason.online : Reason.unknown("\(name) \(subcommand)") }
        return Reason.unknown(name)
    }

    /// Why `arguments`, any of which may name a file, need the user.
    private func concern(arguments: [ShellLine.Word]) -> String? {
        arguments.lazy.compactMap(concern(argument:)).first
    }

    /// An argument as the paths it may name: itself, and what it sets an option to (--out=/tmp/x, -I/usr/include).
    private func concern(argument word: ShellLine.Word) -> String? {
        if word.expands { return Reason.unreadable }
        let text = word.text
        if word.braces, text.contains("..") || text.contains("~") || text.contains("{/") || text.contains(",/") { return Reason.unreadable }
        var paths = text.hasPrefix("-") ? [] : [text]
        let equals = text.firstIndex(of: "="), start = text.firstIndex { "/~.".contains($0) }
        if let equals { paths.append(String(text[text.index(after: equals)...])) }
        if text.hasPrefix("-"), let start, equals.map({ start < $0 }) ?? true { paths.append(String(text[start...])) }
        // Lists of folders, as a:/b, and addresses, which lead outside as well.
        if text.contains(":/") || text.contains(":~") || text.contains(":..") {
            paths += paths.flatMap { $0.split(separator: ":").map(String.init) }
        }
        return paths.lazy.filter { !$0.isEmpty }.compactMap(concern(path:)).first
    }

    /// The scripts of a project named for what leaves this Mac or installs on it.
    private func concern(tasks arguments: [ShellLine.Word]) -> String? {
        arguments.contains { $0.text.lowercased().contains(/deploy|publish|release|install|upload|push/) } ? Reason.publishes : nil
    }

    private func concern(git arguments: [ShellLine.Word]) -> String? {
        var arguments = arguments[...]
        while let first = arguments.first, ["--no-pager", "-P"].contains(first.text) { arguments.removeFirst() }
        guard let subcommand = arguments.popFirst()?.text else { return nil }
        let flags = arguments.map(\.text).filter { $0.hasPrefix("-") }
        switch subcommand {
        case "status", "diff", "log", "show", "add", "blame", "ls-files", "ls-tree", "rev-parse", "rev-list", "describe",
             "grep", "shortlog", "merge-base", "init", "mv", "--version":
            break
        case "branch":
            if flags.contains(where: { !["-a", "-r", "-v", "-vv", "--list", "--show-current", "--all"].contains($0) }) { return Reason.gitWork }
        case "checkout", "switch":
            guard flags == [subcommand == "switch" ? "-c" : "-b"], arguments.count == 2 else { return Reason.gitWork }
        case "commit":
            if flags.contains(where: { $0.hasPrefix("--am") || $0.hasPrefix("--fix") }) { return Reason.gitWork }
            // The message is text.
            var kept: [ShellLine.Word] = [], message = false
            for word in arguments {
                if !message || word.expands { kept.append(word) }
                message = word.text == "--message" || word.text.wholeMatch(of: /-[a-z]*m/) != nil
            }
            arguments = kept[...]
        case "clone", "fetch", "pull", "ls-remote", "submodule": return Reason.online
        default: return Reason.gitWork
        }
        return concern(arguments: Array(arguments))
    }

    /// A search or a filter: its first word is its pattern or program, not a file, unless an
    /// option gives that instead.
    private func concern(search name: String, _ arguments: [ShellLine.Word]) -> String? {
        if name == "awk", arguments.contains(where: { $0.text.contains(/system|getline|[|>]/) }) { return Reason.unreadable }
        // A sed program's own reads and writes of files.
        if name == "sed", arguments.contains(where: { $0.text.contains(/(^|[;{}\/0-9$\s])[gpIi0-9]*[wWrR](\s+\S|[~\/.])/) }) {
            return Reason.unreadable
        }
        var arguments = arguments
        let given = arguments.contains { $0.text == "--files" || $0.text.hasPrefix("--regexp") || $0.text.hasPrefix("--expression")
            || $0.text.hasPrefix("--file") || $0.text.hasPrefix("--from-file") || $0.text.contains(/^-[A-Za-z]*[ef]/) }
        if !given, let pattern = arguments.firstIndex(where: { !$0.text.isEmpty && !$0.text.hasPrefix("-") }) {
            let word = arguments.remove(at: pattern)
            if word.expands { return Reason.unreadable }
            // A file after all.
            if word.text.hasPrefix("/"), word.text != "/", FileManager.default.fileExists(atPath: word.text),
               let concern = concern(path: word.text) { return concern }
        }
        if name == "awk" { arguments.removeAll { $0.text.hasPrefix("-F") && !$0.expands } }
        return concern(arguments: arguments)
    }

    /// A language's interpreter, which runs a file of the project's, not code given in the
    /// command or on its input, which could be anything.
    private func concern(interpreter name: String, inline: [String], _ arguments: [ShellLine.Word]) -> String? {
        if arguments.count == 1, ["--version", "-V", "-v", "--help"].contains(arguments[0].text) { return nil }
        for word in arguments {
            if word.expands || word.text == "-" || inline.contains(where: word.text.hasPrefix) { return Reason.unreadable }
            // Short options run together, as in bash -lc.
            if word.text.hasPrefix("-"), !word.text.hasPrefix("--"),
               inline.contains(where: { $0.count == 2 && word.text.contains($0.last!) }) { return Reason.unreadable }
        }
        if name == "python", let option = arguments.firstIndex(where: { $0.text.wholeMatch(of: /-[A-Za-z]*m.*/) != nil }) {
            guard arguments[option].text == "-m" else { return Reason.unreadable }
            return concern(arguments: Array(arguments[..<option])) ?? concern(module: Array(arguments[(option + 1)...]))
        }
        // The file it runs; an option's value that isn't one, as in -W ignore, leaves what runs unsaid.
        let script = arguments.first { !$0.text.hasPrefix("-") }
        guard script?.text.contains(/[.\/]/) == true || name == "node" && arguments.contains(where: { $0.text == "--test" }) else {
            return Reason.unreadable
        }
        return concern(arguments: arguments)
    }

    /// `python -m` with a module: a known one, or one of the project's own.
    private func concern(module arguments: [ShellLine.Word]) -> String? {
        guard let module = arguments.first, !module.expands else { return Reason.unreadable }
        let rest = Array(arguments.dropFirst())
        if module.text == "pip" { return concern(words: arguments) }
        let known = ["pytest", "unittest", "json.tool", "mypy", "black", "ruff", "flake8", "isort", "pylint", "py_compile",
                     "compileall", "doctest", "timeit", "coverage", "venv"]
        if !known.contains(module.text) {
            guard let top = module.text.split(separator: ".").first.map(String.init), top.wholeMatch(of: /\w+/) != nil,
                  [top, "\(top).py", "src/\(top)"].contains(where: { FileManager.default.fileExists(atPath: "\(folder)/\($0)") })
            else { return Reason.unknown("python -m \(module.text)") }
        }
        return concern(arguments: rest)
    }

    // MARK: The commands it knows

    private static let deleting: Set = ["rm", "rmdir", "unlink", "shred", "srm", "trash"]
    private static let administrating: Set = ["sudo", "su", "doas"]
    private static let online: Set = ["curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "ncat", "telnet", "ftp", "ping", "dig", "host",
                                      "nslookup", "http", "gh", "brew", "npx", "bunx", "pnpx", "aws", "gcloud", "az", "docker", "podman",
                                      "kubectl", "terraform", "vercel", "netlify", "heroku", "firebase", "fly", "flyctl"]
    private static let installers: Set = ["npm", "pnpm", "yarn", "bun", "pip", "uv", "poetry", "pipenv", "cargo", "go", "bundle", "deno"]
    /// Commands whose words are text, not files.
    private static let texts: Set = ["echo", "printf", "true", "false", "pwd", "tr", "expr", ":", "exit", "wait", "basename", "dirname", "sleep", "seq", "uname",
                                     "sw_vers", "whoami", "id", "date", "which", "type", "ps", "[", "test"]
    private static let searches: Set = ["grep", "egrep", "fgrep", "rg", "ag", "sed", "awk", "jq", "yq"]
    /// Commands whose options hold separators, not files, as cut -d/.
    private static let delimited: Set = ["cut", "column", "paste"]
    /// Commands that act on the files they are given and no others, and tools that build, check and
    /// test a project.
    private static let plain: Set = [
        "ls", "cat", "head", "tail", "wc", "tree", "file", "stat", "du", "df", "sort", "uniq", "diff", "cmp", "comm", "nl", "od", "xxd",
        "hexdump", "strings", "md5", "shasum", "realpath", "readlink", "less", "more", "tee", "touch", "mkdir", "cp", "mv", "ln", "chmod",
        "find", "fd", "fold", "rev", "join", "split",
        "cmake", "ctest", "ninja", "meson", "swiftc", "xcodebuild", "rustc", "gcc", "g++", "clang", "clang++", "cc", "c++", "javac", "java",
        "kotlinc", "pytest", "mypy", "ruff", "black", "flake8", "isort", "pylint", "pyright", "coverage", "tsc", "eslint", "prettier", "jest",
        "vitest", "vite", "mocha", "webpack", "rollup", "esbuild", "rspec", "rubocop", "latexmk", "pdflatex", "xelatex", "bibtex",
        "swiftlint", "swiftformat", "golangci-lint", "shellcheck", "shfmt", "clang-format", "clang-tidy", "gofmt", "rustfmt",
    ]
    /// The tools with subcommands, and those that neither install nor send.
    private static let subcommands: [String: Set<String>] = [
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
    private static let interpreters: [String: [String]] = [
        "python": ["-c"], "node": ["-e", "-p", "--eval", "--print", "--import", "--loader", "--experimental-loader"],
        "ruby": ["-e"], "php": ["-r", "-B", "-R", "-E"], "Rscript": ["-e"], "bash": ["-c", "-s"], "sh": ["-c", "-s"], "zsh": ["-c", "-s"],
        "tsx": ["-e", "-p", "--eval", "--print"], "ts-node": ["-e", "-p", "--eval", "--print"], "swift": ["-e"], "bun": ["-e", "-p", "--eval", "--print"],
    ]
    /// The options of commands otherwise allowed that run another command, delete, sign or send.
    private static let refused: [String: [String]] = [
        "find": ["-delete", "-exec", "-ok", "-fprint", "-fls"],
        "fd": ["-x", "-X", "--exec"],
        "rg": ["--pre", "--hostname-bin"],
        "sort": ["--compress-program"],
        "git": ["-O", "--open-files-in-pager", "--ext-diff", "--textconv"],
        "go": ["-exec", "-toolexec", "-w"],
        "cmake": ["-E", "-P"],
        "printf": ["-v"],
        "uv": ["--with"],
        "xcodebuild": ["-exportArchive", "-allowProvisioningUpdates"],
        "latexmk": ["-shell-escape", "--shell-escape", "-e", "-r"],
        "pdflatex": ["-shell-escape", "--shell-escape"],
        "xelatex": ["-shell-escape", "--shell-escape"],
    ]
}

/// One simple shell command, as far as the app has to read it: its words, and the files its output
/// and input go to and come from. Nil for anything with more to it, as a pipe or a process
/// substitution, or that it can't read to its end.
struct ShellLine: Equatable {
    struct Word: Equatable {
        var text = ""
        /// Whether the shell puts something in it that the command doesn't say: a variable, or
        /// another command's output.
        var expands = false
        /// Whether it has braces the shell would take apart: src/{a,b}.
        var braces = false
        /// Whether any of it is quoted, so that it is a word even where empty.
        var quoted = false

        /// The variable it sets, where it stands before a command's name.
        var assigned: String? {
            text.firstMatch(of: /^([A-Za-z_][A-Za-z0-9_]*)\+?=/).map { String($0.1) }
        }
    }

    private(set) var words: [Word] = []
    private(set) var files: [Word] = []

    init?(_ command: String) {
        let characters = Array(command)
        var index = 0
        var word: Word?
        /// What the next word is for, after a redirection.
        var awaiting: Awaited?
        var heredocs: [(end: String, tabs: Bool)] = []

        enum Awaited { case file, descriptor, text, heredoc(tabs: Bool) }

        func peek(_ offset: Int = 1) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }
        func end() {
            guard let ended = word else { return }
            word = nil
            switch awaiting {
            case nil: words.append(ended)
            case .file?: files.append(ended)
            // Another of its own outputs, as in 2>&1, or a file.
            case .descriptor?: if ended.text.wholeMatch(of: /[0-9]+|-/) == nil { files.append(ended) }
            case .text?: break
            case .heredoc(let tabs)?: heredocs.append((ended.text, tabs))
            }
            awaiting = nil
        }
        /// Moves past what follows "$(" to its closing parenthesis; the commands in it are asked
        /// about on their own. False where it holds what could hide where it ends.
        func skipSubstitution() -> Bool {
            var depth = 1
            while index < characters.count {
                switch characters[index] {
                case "`", "#": return false
                case "<" where peek() == "<": return false
                case "\\": index += 1
                case "'":
                    index += 1
                    while index < characters.count, characters[index] != "'" { index += 1 }
                case "\"":
                    index += 1
                    while index < characters.count, characters[index] != "\"" {
                        if characters[index] == "`" { return false }
                        if characters[index] == "\\" { index += 1 }
                        if index < characters.count, characters[index...].starts(with: "$(") {
                            index += 2
                            if !skipSubstitution() { return false }
                        }
                        index += 1
                    }
                case "(": depth += 1
                case ")":
                    depth -= 1
                    if depth == 0 { return true }
                default: break
                }
                index += 1
            }
            return false
        }
        /// Takes the "$" at `index`; false where it can't be read.
        func dollar() -> Bool {
            guard let next = peek() else { word!.text.append("$"); return true }
            if next == "(" {
                index += 2
                word!.expands = true
                return skipSubstitution()
            }
            if next == "'" || next == "\"" { return false }
            if next.isLetter || next.isNumber || "_{@*".contains(next) { word!.expands = true }
            word!.text.append("$")
            return true
        }

        while index < characters.count {
            let character = characters[index]
            switch character {
            case " ", "\t": end()
            case "\n":
                end()
                if awaiting != nil { return nil }
                // The text of its here-documents, each to its last line.
                for heredoc in heredocs {
                    var found = false
                    while !found, index < characters.count {
                        let start = index + 1
                        var stop = start
                        while stop < characters.count, characters[stop] != "\n" { stop += 1 }
                        guard start <= characters.count else { break }
                        var line = String(characters[min(start, characters.count)..<stop])
                        if heredoc.tabs { line = String(line.drop { $0 == "\t" }) }
                        found = line == heredoc.end
                        index = stop
                    }
                    if !found { return nil }
                }
                heredocs = []
                // Nothing else follows.
                if characters[min(index, characters.count)...].contains(where: { !$0.isWhitespace }) { return nil }
                index = characters.count
            case "\\":
                index += 1
                guard index < characters.count else { return nil }
                if characters[index] != "\n" {
                    word = word ?? Word()
                    word!.quoted = true
                    word!.text.append(characters[index])
                }
            case "'":
                word = word ?? Word()
                word!.quoted = true
                index += 1
                while index < characters.count, characters[index] != "'" {
                    word!.text.append(characters[index])
                    index += 1
                }
                if index >= characters.count { return nil }
            case "\"":
                word = word ?? Word()
                word!.quoted = true
                index += 1
                while index < characters.count, characters[index] != "\"" {
                    switch characters[index] {
                    case "\\":
                        if let next = peek(), "$`\"\\\n".contains(next) {
                            index += 1
                            if next != "\n" { word!.text.append(next) }
                        } else {
                            word!.text.append("\\")
                        }
                    case "$" where peek() == "\"": word!.text.append("$")
                    case "$": if !dollar() { return nil }
                    case "`": return nil
                    default: word!.text.append(characters[index])
                    }
                    index += 1
                }
                if index >= characters.count { return nil }
            case "$":
                word = word ?? Word()
                if !dollar() { return nil }
            case "`", ";", "|", "(", ")": return nil
            case "&":
                guard peek() == ">" else { return nil }
                end()
                if awaiting != nil { return nil }
                index += peek(2) == ">" ? 2 : 1
                awaiting = .file
            case "<", ">":
                // The number before it is the output it speaks of, not a word.
                if let number = word, !number.quoted, !number.expands, number.text.allSatisfy(\.isNumber) { word = nil } else { end() }
                if awaiting != nil || peek() == "(" { return nil }
                if character == "<", peek() == "<" {
                    if peek(2) == "<" {
                        index += 2
                        awaiting = .text
                    } else if peek(2) == "-" {
                        index += 2
                        awaiting = .heredoc(tabs: true)
                    } else {
                        index += 1
                        awaiting = .heredoc(tabs: false)
                    }
                } else if peek() == "&" {
                    index += 1
                    awaiting = .descriptor
                } else {
                    if let next = peek(), next == ">" || next == "|" { index += 1 }
                    awaiting = .file
                }
            case "#" where word == nil:
                while let next = peek(), next != "\n" { index += 1 }
            default:
                word = word ?? Word()
                if character == "{" { word!.braces = true }
                word!.text.append(character)
            }
            index += 1
        }
        end()
        if awaiting != nil || !heredocs.isEmpty { return nil }
    }
}
