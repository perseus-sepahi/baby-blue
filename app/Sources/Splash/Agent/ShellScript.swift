// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import Foundation

/// A command line as the shell reads it, as far as the app has to (`AutoReview`): its simple
/// commands in order, each with its words, the files it redirects to and from and the variables
/// set before it, in the groups, loops and conditions they stand in. Nil for a line it can't read
/// to its end, or that uses what it doesn't know, as a function, a `case`, an array or a pattern's
/// group: what the app can't read, it asks about.
struct ShellScript: Equatable {
    /// A word, as the pieces the shell joins.
    struct Word: Equatable {
        enum Part: Equatable {
            /// Text as written, its quotes and escapes taken off.
            case text(String)
            /// A variable's value: $NAME or ${NAME}.
            case variable(String)
            /// Another command's output: $(…) or `…`.
            case output(ShellScript)
            /// Arithmetic, $((…)), with the variables it names.
            case number([String])
            /// A value the line doesn't say: $?, $1, $@.
            case given
            /// $!: the number of the program the line last started with &.
            case process
        }

        var parts: [Part] = []
        /// Whether any of it is quoted, so that it is a word even where empty.
        var quoted = false
        /// Whether it has a pattern the shell matches against files, unquoted: * ? [.
        var matches = false
        /// Whether it has braces the shell may take apart, unquoted: src/{a,b}.
        var braces = false
        /// Whether it starts with the user's home: ~ or ~/….
        var home = false
        /// The variable it sets, where it starts NAME= or NAME+=, unquoted: its first part is
        /// then that much of it, and `value` the rest.
        var sets: String?

        /// Its text, where the line says all of it.
        var literal: String? {
            var text = ""
            for part in parts {
                guard case .text(let piece) = part else { return nil }
                text += piece
            }
            return text
        }

        /// What it sets its variable to.
        var value: Word {
            var value = self
            value.sets = nil
            if sets != nil, !value.parts.isEmpty { value.parts.removeFirst() }
            return value
        }

        /// The commands whose output it holds.
        var outputs: [ShellScript] {
            parts.compactMap { if case .output(let script) = $0 { script } else { nil } }
        }

        fileprivate mutating func append(_ text: String) {
            if case .text(let last)? = parts.last, !sealed {
                parts[parts.count - 1] = .text(last + text)
            } else {
                parts.append(.text(text))
                sealed = false
            }
        }

        /// Whether the next text starts a part of its own, as after NAME=.
        fileprivate var sealed = false

        /// A word the line doesn't say, as one that `xargs` or `find` gives the command it runs.
        static var unsaid: Word {
            var word = Word()
            word.parts = [.given]
            return word
        }
    }

    /// The text of a here-document, which comes on the lines after its command.
    final class Document: Equatable {
        /// What it holds: with the variables and commands the shell puts in it, unless its end was quoted.
        fileprivate(set) var text = Word()

        static func == (a: Document, b: Document) -> Bool { a.text == b.text }
    }

    struct Redirection: Equatable {
        enum Kind: Equatable {
            case read, write, append
            /// One of its own outputs or inputs, as 2>&1.
            case same
            /// <<< TEXT
            case text
            case document(Document)
        }

        var kind: Kind
        /// The file, or a here-string's text.
        var target: Word?

        /// Whether it puts something in a file.
        var writes: Bool { kind == .write || kind == .append }
    }

    struct Command: Equatable {
        /// The variables set before its name; alone, with no words, they are the shell's own.
        var sets: [Word] = []
        var words: [Word] = []
        var redirections: [Redirection] = []
        /// Whether another command's output is its input.
        var piped = false

        /// What it reads as its input, where the line itself gives it: a here-document's or a
        /// here-string's text.
        var input: Word? {
            for redirection in redirections.reversed() {
                switch redirection.kind {
                case .document(let document): return document.text
                case .text: return redirection.target
                case .read: return nil
                default: continue
                }
            }
            return nil
        }
    }

    indirect enum Step: Equatable {
        case command(Command)
        /// ( … ), which keeps to itself the folder it moves to and what it sets, or { … }.
        case group([Step], apart: Bool, redirections: [Redirection])
        /// for NAME in WORDS; do … done
        case each(String, in: [Word], [Step], redirections: [Redirection])
        /// while, until and if: their conditions and bodies, any of which may run.
        case branches([[Step]], redirections: [Redirection])
        /// [[ … ]]
        case test([Word])
        /// NAME() { … }: a function of the line's own, by its name, which its later commands may run.
        case function(String, [Step])
    }

    let steps: [Step]

    init?(_ line: String) {
        var reader = Reader(line)
        guard let steps = try? reader.script() else { return nil }
        self.steps = steps
    }

    fileprivate init(steps: [Step]) {
        self.steps = steps
    }

    /// Every simple command with a name, in the line's order, those whose output a word holds after
    /// the command of that word: as OpenCode names a line's commands.
    var commands: [Command] {
        func words(_ words: [Word]) -> [Command] { words.flatMap { $0.outputs.flatMap(\.commands) } }
        func redirected(_ redirections: [Redirection]) -> [Command] {
            redirections.flatMap { redirection -> [Command] in
                var held = redirection.target.map { [$0] } ?? []
                if case .document(let document) = redirection.kind { held.append(document.text) }
                return words(held)
            }
        }
        func all(_ steps: [Step]) -> [Command] {
            steps.flatMap { step -> [Command] in
                switch step {
                case .command(let command):
                    (command.words.isEmpty ? [] : [command]) + words(command.sets + command.words) + redirected(command.redirections)
                case .group(let steps, _, let redirections): all(steps) + redirected(redirections)
                case .each(_, let values, let steps, let redirections): words(values) + all(steps) + redirected(redirections)
                case .branches(let parts, let redirections): parts.flatMap(all) + redirected(redirections)
                case .test(let tested): words(tested)
                case .function(_, let steps): all(steps)
                }
            }
        }
        return all(steps)
    }
}

/// Reads a command line, a character at a time, as the shell's grammar goes.
private struct Reader {
    struct Unreadable: Error {}

    private let characters: [Character]
    private var index = 0
    /// The here-documents whose text is still to come, after the next line break.
    private var documents: [(document: ShellScript.Document, end: String, tabs: Bool, quoted: Bool)] = []
    private var depth = 0

    /// The words that mean something where a command's name would stand.
    private static let reserved: Set = ["{", "}", "!", "time", "for", "while", "until", "if", "then", "else", "elif", "fi", "do", "done",
                                        "case", "esac", "select", "function", "coproc", "[[", "]]", "repeat", "foreach", "end", "nocorrect"]
    private static let ends: Set<Character> = [" ", "\t", "\n", ";", "&", "|", "<", ">", ")"]

    init(_ text: String) {
        characters = Array(text)
    }

    private var current: Character? { index < characters.count ? characters[index] : nil }

    private func peek(_ offset: Int = 1) -> Character? {
        index + offset < characters.count ? characters[index + offset] : nil
    }

    private func starts(_ text: String) -> Bool {
        characters[index...].starts(with: text)
    }

    mutating func script() throws -> [ShellScript.Step] {
        let steps = try list(until: [])
        guard index == characters.count, documents.isEmpty else { throw Unreadable() }
        return steps
    }

    // MARK: Lists

    /// Moves past spaces, comments and lines that go on; past line breaks too, where `lines`.
    private mutating func skip(lines: Bool) throws {
        while let character = current {
            if character == " " || character == "\t" {
                index += 1
            } else if character == "\\", peek() == "\n" {
                index += 2
            } else if character == "#" {
                while let next = current, next != "\n" { index += 1 }
            } else if character == "\n", lines {
                try lineBreak()
            } else {
                break
            }
        }
    }

    /// Takes a line break, and the here-documents that start after it, each to its last line.
    private mutating func lineBreak() throws {
        index += 1
        for (document, end, tabs, quoted) in documents {
            var lines: [String] = []
            while true {
                guard index < characters.count else { throw Unreadable() }
                var stop = index
                while stop < characters.count, characters[stop] != "\n" { stop += 1 }
                var line = String(characters[index..<stop])
                if tabs { line = String(line.drop { $0 == "\t" }) }
                index = min(stop + 1, characters.count)
                if line == end { break }
                lines.append(line)
            }
            let body = lines.joined(separator: "\n")
            if quoted {
                document.text.append(body)
                document.text.quoted = true
            } else {
                var inner = Reader(body)
                inner.depth = depth + 1
                document.text = try inner.quotedText()
            }
        }
        documents = []
    }

    /// The text of a here-document the shell fills in, read as inside double quotes.
    private mutating func quotedText() throws -> ShellScript.Word {
        guard depth < 12 else { throw Unreadable() }
        var word = ShellScript.Word()
        word.quoted = true
        while let character = current {
            switch character {
            case "\\":
                if let next = peek(), "$`\\\n".contains(next) {
                    index += 2
                    if next != "\n" { word.append(String(next)) }
                } else {
                    word.append("\\")
                    index += 1
                }
            case "$": try dollar(&word, quoted: true)
            case "`": try backtick(&word)
            default:
                word.append(String(character))
                index += 1
            }
        }
        return word
    }

    /// The commands up to the end, a closing parenthesis, or one of the words `stops`.
    private mutating func list(until stops: Set<String>) throws -> [ShellScript.Step] {
        depth += 1
        defer { depth -= 1 }
        guard depth < 24 else { throw Unreadable() }
        var steps: [ShellScript.Step] = []
        while true {
            try skip(lines: true)
            guard let character = current, character != ")" else { break }
            if let word = try reservedWord(), stops.contains(word) { break }
            steps += try chain()
            try skip(lines: false)
            guard let separator = current, separator != ")" else { break }
            switch separator {
            case ";":
                guard peek() != ";" else { throw Unreadable() }
                index += 1
            case "&": index += 1
            case "\n": try lineBreak()
            default: throw Unreadable()
            }
        }
        return steps
    }

    /// Pipelines joined by && and ||: any of them may run.
    private mutating func chain() throws -> [ShellScript.Step] {
        var steps = try pipeline()
        while true {
            try skip(lines: false)
            guard starts("&&") || starts("||") else { break }
            index += 2
            try skip(lines: true)
            steps += try pipeline()
        }
        return steps
    }

    private mutating func pipeline() throws -> [ShellScript.Step] {
        var steps = try command(piped: false)
        while true {
            try skip(lines: false)
            guard current == "|", peek() != "|" else { break }
            index += peek() == "&" ? 2 : 1
            try skip(lines: true)
            steps += try command(piped: true)
        }
        return steps
    }

    // MARK: Commands

    /// The reserved word next, where one stands as a word of its own, unquoted; it stays to be taken.
    private mutating func reservedWord() throws -> String? {
        let start = index
        defer { index = start }
        var length = 0
        while start + length < characters.count, !Self.ends.contains(characters[start + length]), characters[start + length] != "(" {
            length += 1
            if length > 9 { return nil }
        }
        let text = String(characters[start..<(start + length)])
        return Self.reserved.contains(text) ? text : nil
    }

    /// The name of the function defined next, NAME(), taken with its parentheses; nil where none is.
    private mutating func functionName() -> String? {
        var cursor = index
        var name = ""
        while cursor < characters.count, characters[cursor].isASCII, characters[cursor].isLetter || characters[cursor].isNumber || "_-".contains(characters[cursor]) {
            name.append(characters[cursor])
            cursor += 1
        }
        guard let first = name.first, first.isLetter || first == "_" else { return nil }
        while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
        guard cursor < characters.count, characters[cursor] == "(" else { return nil }
        cursor += 1
        while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
        guard cursor < characters.count, characters[cursor] == ")" else { return nil }
        index = cursor + 1
        return name
    }

    private mutating func take(_ word: String) throws {
        try skip(lines: true)
        guard try reservedWord() == word else { throw Unreadable() }
        index += word.count
    }

    private mutating func command(piped: Bool) throws -> [ShellScript.Step] {
        try skip(lines: false)
        if current == "(" {
            // ((…)) is arithmetic.
            guard peek() != "(" else { throw Unreadable() }
            index += 1
            let steps = try list(until: [])
            guard current == ")" else { throw Unreadable() }
            index += 1
            return [.group(steps, apart: true, redirections: try redirections())]
        }
        switch try reservedWord() {
        case nil:
            if let name = functionName() {
                // NAME() and then its body, a group.
                try skip(lines: true)
                guard current == "{" || current == "(", let body = try command(piped: false).first, case .group(let steps, _, let redirections) = body,
                      redirections.isEmpty else { throw Unreadable() }
                return [.function(name, steps)]
            }
            return [.command(try simple(piped: piped))]
        case "{"?:
            index += 1
            let steps = try list(until: ["}"])
            try take("}")
            return [.group(steps, apart: false, redirections: try redirections())]
        case "!"?:
            index += 1
            return try command(piped: piped)
        case "time"?:
            index += 4
            return try command(piped: piped)
        case "for"?:
            index += 3
            try skip(lines: false)
            guard let name = try word()?.literal, name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil else { throw Unreadable() }
            try skip(lines: false)
            var values: [ShellScript.Word] = []
            if starts("in"), peek(2).map(Self.ends.contains) ?? true {
                index += 2
                while true {
                    try skip(lines: false)
                    guard let value = try word() else { break }
                    values.append(value)
                }
            }
            try skip(lines: false)
            if current == ";" { index += 1 }
            try take("do")
            let body = try list(until: ["done"])
            try take("done")
            return [.each(name, in: values, body, redirections: try redirections())]
        case "while"?, "until"?:
            index += 5
            let condition = try list(until: ["do"])
            try take("do")
            let body = try list(until: ["done"])
            try take("done")
            return [.branches([condition, body], redirections: try redirections())]
        case "if"?:
            index += 2
            var parts = [try list(until: ["then"])]
            try take("then")
            while true {
                parts.append(try list(until: ["elif", "else", "fi"]))
                switch try reservedWord() {
                case "elif"?:
                    index += 4
                    parts.append(try list(until: ["then"]))
                    try take("then")
                case "else"?:
                    index += 4
                    parts.append(try list(until: ["fi"]))
                    try take("fi")
                    return [.branches(parts, redirections: try redirections())]
                case "fi"?:
                    index += 2
                    return [.branches(parts, redirections: try redirections())]
                default: throw Unreadable()
                }
            }
        case "[["?:
            index += 2
            return [.test(try test())]
        default:
            // A function, a case, or a word that ends what was never begun.
            throw Unreadable()
        }
    }

    /// The words of [[ … ]], whose operators are not the line's.
    private mutating func test() throws -> [ShellScript.Word] {
        var words: [ShellScript.Word] = []
        while true {
            try skip(lines: true)
            guard let character = current else { throw Unreadable() }
            if starts("]]"), peek(2).map(Self.ends.contains) ?? true {
                index += 2
                return words
            }
            if "()<>&|!=~".contains(character) {
                index += 1
            } else if let word = try word(tested: true) {
                words.append(word)
            } else {
                throw Unreadable()
            }
        }
    }

    private mutating func redirections() throws -> [ShellScript.Redirection] {
        var found: [ShellScript.Redirection] = []
        while true {
            try skip(lines: false)
            guard let redirection = try redirection() else { return found }
            found.append(redirection)
        }
    }

    private mutating func simple(piped: Bool) throws -> ShellScript.Command {
        var command = ShellScript.Command(piped: piped)
        while true {
            try skip(lines: false)
            if let redirection = try redirection() {
                command.redirections.append(redirection)
                continue
            }
            guard let word = try word() else { break }
            if command.words.isEmpty, word.sets != nil {
                command.sets.append(word)
            } else {
                // A closing brace as a word of its own ends a group in zsh, and is a word in bash.
                if !word.quoted, word.literal == "}" { throw Unreadable() }
                command.words.append(word)
            }
        }
        // name() { … } defines a function; (…) after a word is a pattern's group or an array.
        if current == "(" { throw Unreadable() }
        guard !command.words.isEmpty || !command.sets.isEmpty || !command.redirections.isEmpty else { throw Unreadable() }
        return command
    }

    // MARK: Redirections

    private mutating func redirection() throws -> ShellScript.Redirection? {
        var cursor = index
        while cursor < characters.count, characters[cursor].isASCII, characters[cursor].isNumber { cursor += 1 }
        // &> and &>> send both outputs to a file.
        if cursor == index, current == "&", peek() == ">" { cursor += 1 }
        guard cursor < characters.count, characters[cursor] == "<" || characters[cursor] == ">" else { return nil }
        index = cursor
        let reads = characters[index] == "<"
        var kind = ShellScript.Redirection.Kind.read
        /// A here-document, and whether the tabs its lines start with go.
        var heredoc: Bool?
        if reads {
            if starts("<<<") {
                index += 3
                kind = .text
            } else if starts("<<") {
                index += 2
                heredoc = current == "-"
                if heredoc == true { index += 1 }
            } else if starts("<(") || starts("<>") {
                throw Unreadable()
            } else if starts("<&") {
                index += 2
                kind = .same
            } else {
                index += 1
            }
        } else {
            if starts(">(") {
                throw Unreadable()
            } else if starts(">>") {
                index += 2
                kind = .append
            } else if starts(">&") {
                index += 2
                kind = .same
            } else {
                index += 1
                kind = .write
            }
            if kind != .same, current == "|" { index += 1 }
            if current == "!" { throw Unreadable() }
        }
        try skip(lines: false)
        guard let target = try word() else { throw Unreadable() }
        if let heredoc {
            guard let end = target.literal, !end.isEmpty else { throw Unreadable() }
            let text = ShellScript.Document()
            documents.append((text, end, heredoc, target.quoted))
            return ShellScript.Redirection(kind: .document(text), target: nil)
        }
        if kind == .same {
            // Another of its own, as in 2>&1 and >&-, or a file for both outputs.
            if let text = target.literal, text.wholeMatch(of: /[0-9]+-?|-/) != nil { return ShellScript.Redirection(kind: .same, target: nil) }
            return ShellScript.Redirection(kind: reads ? .read : .write, target: target)
        }
        return ShellScript.Redirection(kind: kind, target: target)
    }

    // MARK: Words

    /// The word next, nil where none starts here. In a test, `tested`, an equals sign may start one.
    private mutating func word(tested: Bool = false) throws -> ShellScript.Word? {
        var word = ShellScript.Word()
        var began = false
        /// The unquoted text so far while the word holds nothing else: a name being set.
        var plain: String? = ""
        /// Whether a ~ here would be the home: at the word's start, and after NAME=.
        var leads = true
        loop: while let character = current {
            switch character {
            case " ", "\t", "\n", ";", "&", "|", "<", ">", ")":
                break loop
            case "(":
                // A test's own parenthesis ends its word; anywhere else it is a pattern's group.
                if tested { break loop }
                throw Unreadable()
            case "\\":
                guard let next = peek() else { throw Unreadable() }
                index += 2
                if next == "\n" { continue }
                word.append(String(next))
                word.quoted = true
                plain = nil
            case "'":
                index += 1
                var text = ""
                while let next = current, next != "'" {
                    text.append(next)
                    index += 1
                }
                guard current == "'" else { throw Unreadable() }
                index += 1
                word.append(text)
                word.quoted = true
                plain = nil
            case "\"":
                try double(&word)
                plain = nil
            case "`":
                try backtick(&word)
                plain = nil
            case "$":
                try dollar(&word, quoted: false)
                plain = nil
            case "~" where leads:
                // ~name, ~+ and ~- are other folders.
                guard peek().map({ Self.ends.contains($0) || $0 == "/" }) ?? true else { throw Unreadable() }
                word.home = true
                word.append("~")
                index += 1
                plain = nil
            case "=" where !began && !tested:
                // zsh's =command is that command's file, and no word where there is none: nothing the line says.
                word.parts.append(.given)
                index += 1
                plain = nil
            case "=":
                index += 1
                if let name = plain, word.sets == nil, name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*\+?/) != nil {
                    // An array, NAME=(…), is nothing it reads.
                    if current == "(" || name.hasSuffix("+") { throw Unreadable() }
                    word.sets = name
                    word.append("=")
                    word.sealed = true
                    plain = nil
                    began = true
                    leads = true
                    continue
                }
                word.append("=")
                plain = nil
            case "*", "?", "[":
                word.matches = true
                word.append(String(character))
                index += 1
                plain = nil
            case "{":
                // {} is find's own; any other may be taken apart.
                if peek() != "}" { word.braces = true }
                word.append("{")
                index += 1
                plain = nil
            default:
                word.append(String(character))
                plain?.append(character)
                index += 1
            }
            began = true
            leads = false
        }
        guard began else { return nil }
        // A word of quotes alone is a word of nothing.
        if word.parts.isEmpty { word.parts = [.text("")] }
        return word
    }

    private mutating func double(_ word: inout ShellScript.Word) throws {
        index += 1
        word.quoted = true
        while let character = current, character != "\"" {
            switch character {
            case "\\":
                if let next = peek(), "$`\"\\\n".contains(next) {
                    index += 2
                    if next != "\n" { word.append(String(next)) }
                } else {
                    word.append("\\")
                    index += 1
                }
            case "$": try dollar(&word, quoted: true)
            case "`": try backtick(&word)
            default:
                word.append(String(character))
                index += 1
            }
        }
        guard current == "\"" else { throw Unreadable() }
        index += 1
    }

    /// `…`: a command whose output the word holds.
    private mutating func backtick(_ word: inout ShellScript.Word) throws {
        index += 1
        var inner = ""
        while let character = current, character != "`" {
            if character == "\\", let next = peek(), "`\\$".contains(next) {
                inner.append(next)
                index += 2
            } else {
                inner.append(character)
                index += 1
            }
        }
        guard current == "`", depth < 12 else { throw Unreadable() }
        index += 1
        var reader = Reader(inner)
        reader.depth = depth + 1
        word.parts.append(.output(ShellScript(steps: try reader.script())))
        word.sealed = false
    }

    /// Takes the "$" at `index` and what it stands for.
    private mutating func dollar(_ word: inout ShellScript.Word, quoted: Bool) throws {
        guard let next = peek() else {
            word.append("$")
            index += 1
            return
        }
        if next == "(", peek(2) == "(" {
            // $((…)): numbers, and the variables it names.
            index += 3
            var open = 0
            var text = ""
            while let character = current {
                // A command whose output is one of its numbers: read as any other, and a number here.
                if character == "$", peek() == "(", peek(2) != "(" {
                    index += 2
                    let steps = try list(until: [])
                    guard current == ")" else { throw Unreadable() }
                    index += 1
                    word.parts.append(.output(ShellScript(steps: steps)))
                    text.append("0")
                    continue
                }
                if character == "(" { open += 1 }
                if character == ")" {
                    if open == 0 { break }
                    open -= 1
                }
                text.append(character)
                index += 1
            }
            // A "$" only before a name, but for the commands taken above.
            guard starts("))"), text.wholeMatch(of: /(?:[A-Za-z0-9_ \t+\-*\/%()<>=!&|^~?:,]|\$[A-Za-z_])*/) != nil else { throw Unreadable() }
            index += 2
            word.parts.append(.number(text.matches(of: /[A-Za-z_][A-Za-z0-9_]*/).map { String($0.output) }))
        } else if next == "(" {
            index += 2
            let steps = try list(until: [])
            guard current == ")" else { throw Unreadable() }
            index += 1
            word.parts.append(.output(ShellScript(steps: steps)))
        } else if next == "{" {
            // ${NAME}; anything else in braces changes the value in ways it doesn't read.
            index += 2
            var name = ""
            while let character = current, character != "}" {
                name.append(character)
                index += 1
            }
            guard current == "}" else { throw Unreadable() }
            index += 1
            if name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil {
                word.parts.append(.variable(name))
            } else if name.wholeMatch(of: /[0-9]+|[?#$!@*-]/) != nil {
                word.parts.append(name == "!" ? .process : .given)
            } else {
                throw Unreadable()
            }
        } else if next.isASCII, next.isLetter || next == "_" {
            index += 1
            var name = ""
            while let character = current, character.isASCII, character.isLetter || character.isNumber || character == "_" {
                name.append(character)
                index += 1
            }
            // zsh's $name[1] is a part of its value.
            if current == "[" { throw Unreadable() }
            word.parts.append(.variable(name))
        } else if next.isASCII, next.isNumber || "?#$!@*-".contains(next) {
            index += 2
            word.parts.append(next == "!" ? .process : .given)
        } else if !quoted, next == "'" || next == "\"" {
            // $'…' and $"…" are strings with rules of their own.
            throw Unreadable()
        } else {
            word.append("$")
            index += 1
            return
        }
        word.sealed = false
    }
}
