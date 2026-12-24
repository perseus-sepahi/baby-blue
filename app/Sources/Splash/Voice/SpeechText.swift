// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import Foundation

/// A reply's Markdown turned into the sentences a voice reads, as it streams: fed text as it
/// comes, it gives back each sentence once it is whole, and the rest at the end.
///
/// What is read: headings, list items and paragraphs, as sentences; links by their text; short
/// inline code as written; a code block or a table as one short phrase; no emoji, markers or
/// markup.
struct SpeechText {
    /// Said once for a code block, and for a table.
    static let codePhrase = "Code on screen."
    static let tablePhrase = "Table on screen."
    static let mathPhrase = "Equation on screen."

    private var pending = ""
    private var inCode = false
    private var inTable = false
    /// The mark that ends the block of math under way, as `$$` or `\]`.
    private var inMath: String?
    /// Speech text not yet a whole sentence.
    private var speech = ""

    /// The sentences that `text`, the next piece of the reply, completes.
    mutating func feed(_ text: String) -> [String] {
        pending += text
        var lines: [String] = []
        while let end = pending.firstIndex(of: "\n") {
            lines.append(String(pending[..<end]))
            pending = String(pending[pending.index(after: end)...])
        }
        for line in lines { take(line) }
        takeWholeSentences()
        return sentences(final: false)
    }

    /// Takes the sentences the line under way has finished, so that a long paragraph is read as
    /// it comes, not once its line ends: up to its last sentence mark followed by a space, unless
    /// the line may be a code fence or a table, or an inline link or code is still open there.
    private mutating func takeWholeSentences() {
        guard !inCode else { return }
        let trimmed = pending.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, !"`~|".contains(first) else { return }
        guard let boundary = pending.ranges(of: /[.!?…؟]["'”’)\]]*\s/).last else { return }
        let prefix = pending[..<boundary.upperBound]
        // The mark of a numbered item, "1. ", ends no sentence: taken alone, its item would be read as no item.
        if prefix.trimmingCharacters(in: .whitespaces).wholeMatch(of: /(>\s*)*\d{1,3}[.)]/) != nil { return }
        let opened = prefix.filter { $0 == "[" }.count, closed = prefix.filter { $0 == "]" }.count
        guard prefix.filter({ $0 == "`" }).count.isMultiple(of: 2), opened == closed else { return }
        take(String(prefix))
        pending = String(pending[boundary.upperBound...])
    }

    /// The sentences left once the reply has ended.
    mutating func finish() -> [String] {
        if !pending.isEmpty { take(pending) }
        pending = ""
        return sentences(final: true)
    }

    /// The whole of `markdown`, as sentences.
    /// Sentences of up to this many words are read whole.
    static let wholeUpTo = 10
    /// The fewest words of a piece cut from a longer sentence, and the most before it is cut at a
    /// word.
    static let shortest = 3, longest = 16

    /// `sentence` in pieces Kokoro reads soon: it reads a sentence whole before a sound of it is
    /// heard, and a long one takes it many times longer (40 words, 1.7 s; 8 words, 0.12 s). A long
    /// sentence is cut after its commas, semicolons, colons and dashes, each piece of at least
    /// `shortest` words; a piece still over `longest` words is cut at a word, before "and", "but",
    /// "or", "so", "which" or "that" where one is near its middle.
    static func pieces(of sentence: String) -> [String] {
        let words = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count > wholeUpTo else { return [sentence] }
        var pieces: [[String]] = [[]]
        for (index, word) in words.enumerated() {
            pieces[pieces.count - 1].append(word)
            let pause = word.hasSuffix(",") || word.hasSuffix(";") || word.hasSuffix(":")
                || ["—", "–", "-"].contains(word) || word.hasSuffix("—") || word.hasSuffix("–")
            if pause, pieces[pieces.count - 1].count >= shortest, words.count - index - 1 >= shortest {
                pieces.append([])
            }
        }
        if pieces.last?.isEmpty == true { pieces.removeLast() }
        return pieces.flatMap(cut).map { $0.joined(separator: " ") }
    }

    /// `words` in pieces of at most `longest` words, each cut at a word.
    private static func cut(_ words: [String]) -> [[String]] {
        guard words.count > longest else { return [words] }
        let middle = words.count / 2
        let joins: Set<String> = ["and", "but", "or", "so", "which", "that", "because", "while", "where", "when"]
        let at = (shortest...(words.count - shortest))
            .filter { joins.contains(words[$0].lowercased()) }
            .min { abs($0 - middle) < abs($1 - middle) }
            .flatMap { abs($0 - middle) <= words.count / 4 ? $0 : nil } ?? middle
        return cut(Array(words[..<at])) + cut(Array(words[at...]))
    }

    static func sentences(of markdown: String) -> [String] {
        var text = SpeechText()
        return text.feed(markdown) + text.finish()
    }

    // MARK: - Lines

    private mutating func take(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            if !inCode { endBlock(); speech += " " + Self.codePhrase + " " }
            inCode.toggle()
            return
        }
        if inCode { return }
        // A block of math is said to be on screen; a blank line ends one left open, as the page
        // ends it (markdown.js).
        if let close = inMath {
            if trimmed.isEmpty { inMath = nil; endBlock() }
            else if trimmed.hasSuffix(close) { inMath = nil }
            return
        }
        if !trimmed.hasPrefix("$$$"), let (open, close) = [("$$", "$$"), ("\\[", "\\]")].first(where: { trimmed.hasPrefix($0.0) }) {
            let rest = trimmed.dropFirst(open.count).trimmingCharacters(in: .whitespaces)
            if rest.hasSuffix(close) || !rest.contains(close) {
                endBlock()
                speech += " " + Self.mathPhrase + " "
                if !rest.hasSuffix(close) { inMath = close }
                return
            }
        }
        if trimmed.hasPrefix("|") {
            if !inTable { endBlock(); speech += " " + Self.tablePhrase + " " }
            inTable = true
            return
        }
        inTable = false
        if trimmed.isEmpty || trimmed.allSatisfy({ "-*_=".contains($0) }) {
            endBlock()
            return
        }
        var text = trimmed
        // Headings, quotes and list markers.
        let isHeading = text.hasPrefix("#")
        text = text.replacing(/^#{1,6}\s+/, with: "")
        text = text.replacing(/^(>\s*)+/, with: "")
        let isItem = text.contains(/^([-*+]|\d{1,3}[.)])\s+/)
        text = text.replacing(/^([-*+]|\d{1,3}[.)])\s+(\[[ xX]\]\s+)?/, with: "")
        text = Self.inline(text)
        guard !text.isEmpty else { return }
        // A heading or a list item is a sentence of its own.
        if isHeading || isItem {
            endBlock()
            speech += " " + Self.ended(text) + " "
        } else {
            // A line's end is a space: a sentence it ends is whole.
            speech += " " + text + " "
        }
    }

    /// Ends the paragraph under way, as a blank line does.
    private mutating func endBlock() {
        let trimmed = speech.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        speech = " " + Self.ended(trimmed) + " "
    }

    /// `text` with a closing mark, which a heading or an item often lacks.
    private static func ended(_ text: String) -> String {
        guard let last = text.last, !".!?…:;؟".contains(last) else { return text }
        return text + "."
    }

    /// `text` without inline Markdown, emoji or markup.
    static func inline(_ text: String) -> String {
        var text = text
        text = text.replacing(/!\[([^\]]*)\]\([^)]*\)/, with: "")                       // images
        text = text.replacing(/\[([^\]]+)\]\([^)]*\)/) { String($0.output.1) }           // links
        text = text.replacing(/<https?:\/\/[^>]+>/, with: "a link")
        text = text.replacing(/https?:\/\/\S+/, with: "a link")
        text = text.replacing(/`([^`]+)`/) { match in                                    // inline code
            let code = String(match.output.1)
            return code.count <= 24 ? code : "code"
        }
        // Math within a line, read in words where it is short, as the page's rules find it.
        text = text.replacing(/\$\$(.+?)\$\$/) { Self.spoken(math: String($0.output.1)) }
        text = text.replacing(/\\\[(.+?)\\\]/) { Self.spoken(math: String($0.output.1)) }
        text = text.replacing(/\\\((.+?)\\\)/) { Self.spoken(math: String($0.output.1)) }
        text = text.replacing(/(^|[^\w\\$])\$([^\s$](?:[^$\n]*[^\s$\\])?)\$(?![\w$])/) { match in
            let tex = String(match.output.2)
            return String(match.output.1) + (tex.allSatisfy { $0.isNumber || ".,".contains($0) } ? "$\(tex)$" : Self.spoken(math: tex))
        }
        // HTML's tags go; what only looks like one stays as its words: "<your name>", and "x < 10 and y > 5" whole.
        text = text.replacing(/<\/?([A-Za-z][A-Za-z0-9-]*)((?:\s[^<>]*)?)\/?>/) { match in
            Self.tags.contains(match.output.1.lowercased()) ? "" : "\(match.output.1)\(match.output.2)"
        }
        text = text.replacing(/(\*\*|__|\*|~~)/, with: "")                               // emphasis
        // _emphasis_, not snake_case.
        text = text.replacing(/(^|\s)_(\S)/) { "\($0.output.1)\($0.output.2)" }
        text = text.replacing(/(\S)_(\s|$|[.,;:!?])/) { "\($0.output.1)\($0.output.2)" }
        text = text.replacing(/\$+/, with: "")
        text = String(text.unicodeScalars.filter { !Self.isEmoji($0) }.map(Character.init))
        text = text.replacing(/\s+/, with: " ")
        // What an emoji or a link left before a mark: "in Q4 ." is "in Q4.".
        text = text.replacing(/\s([.,;:!?…؟])/) { String($0.output.1) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// HTML's tags a reply may hold, which say nothing.
    private static let tags: Set<String> = [
        "a", "b", "i", "u", "s", "em", "strong", "br", "p", "div", "span", "code", "pre", "ul", "ol", "li", "h1", "h2", "h3", "h4", "h5", "h6",
        "table", "thead", "tbody", "tr", "td", "th", "sup", "sub", "img", "hr", "blockquote", "details", "summary", "kbd", "mark", "small", "del", "ins",
    ]

    /// Names for TeX's commands, said in place of them; a command without one is said by its name,
    /// as Greek letters are ("\\rho", "rho").
    private static let mathWords: [String: String] = [
        "cdot": "times", "times": "times", "div": "divided by", "pm": "plus or minus", "mp": "minus or plus",
        "le": "is at most", "leq": "is at most", "ge": "is at least", "geq": "is at least", "ne": "is not", "neq": "is not",
        "approx": "is about", "sim": "is about", "equiv": "is equivalent to", "propto": "is proportional to",
        "to": "to", "rightarrow": "to", "Rightarrow": "implies", "implies": "implies", "infty": "infinity",
        "sum": "the sum of", "prod": "the product of", "int": "the integral of", "lim": "the limit of",
        "in": "in", "circ": "degrees", "ldots": "and so on", "cdots": "and so on", "dots": "and so on",
        "ln": "the natural log of", "log": "the log of", "sqrt": "the square root of",
    ]

    /// TeX said in words, where it is short: "F = ma", "F equals m a"; else "an equation".
    static func spoken(math tex: String) -> String {
        var text = tex
        // The words put in its place, each kept as a mark until the letters of its variables are
        // taken apart: "to the power of" is no t, o, t, h, e.
        var phrases: [String] = []
        func phrase(_ words: String) -> String {
            phrases.append(words)
            return " \u{E000}\(phrases.count - 1)\u{E001} "
        }
        text = text.replacing(/\\[dt]?frac\{([^{}]*)\}\{([^{}]*)\}/) { " \($0.output.1)\(phrase("over"))\($0.output.2) " }
        text = text.replacing(/\\sqrt\{([^{}]*)\}/) { "\(phrase("the square root of"))\($0.output.1) " }
        // Fonts, sizes and spaces say nothing; a word in \text is said as it is.
        text = text.replacing(/\\(mathbf|mathrm|mathit|mathcal|mathbb|mathsf|boldsymbol|bm|text|textrm|textbf|operatorname|vec|hat|bar|tilde|dot|overline|left|right|big|Big|bigg|Bigg|displaystyle)(?![A-Za-z])/, with: " ")
        text = text.replacing(/\\[,;:! ]|~/, with: " ")
        // ^2 and ^{2}, not the 2 that begins ^{2n}.
        text = text.replacing(/\^(?:\{2\}|2(?![\d]))/) { _ in phrase("squared") }
        text = text.replacing(/\^(?:\{3\}|3(?![\d]))/) { _ in phrase("cubed") }
        text = text.replacing(/\^\{([^{}]*)\}|\^(\S)/) { "\(phrase("to the power of"))\($0.output.1 ?? $0.output.2 ?? "") " }
        text = text.replacing(/_\{([^{}]*)\}|_(\S)/) { " \($0.output.1 ?? $0.output.2 ?? "") " }
        // Letters side by side are each a variable, "ma" is m times a; words of four or more stay.
        let functions: Set<String> = ["sin", "cos", "tan", "log", "ln", "exp", "max", "min", "lim", "det", "mod", "gcd", "abs"]
        text = text.replacing(/(^|[^\\A-Za-z])([A-Za-z]{2,3})(?![A-Za-z])/) { match in
            let run = String(match.output.2)
            return String(match.output.1) + (functions.contains(run) ? run : run.map(String.init).joined(separator: " "))
        }
        text = text.replacing(/\\([A-Za-z]+)/) { Self.mathWords[String($0.output.1)].map { " \($0) " } ?? " \($0.output.1) " }
        text = text.replacing(/[{}]/, with: " ")
        text = text.replacing(/=/, with: " equals ")
        text = text.replacing(/\+/, with: " plus ")
        // In math, a dash is a minus.
        text = text.replacing(/[-−]/, with: " minus ")
        text = text.replacing(/</, with: " is less than ")
        text = text.replacing(/>/, with: " is greater than ")
        for (index, words) in phrases.enumerated() { text = text.replacingOccurrences(of: "\u{E000}\(index)\u{E001}", with: words) }
        text = text.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return "" }
        return text.contains("\\") || text.count > 60 ? "an equation" : text
    }

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        if properties.isEmojiPresentation { return true }
        // Pictographs shown as text by default, joiners and variation selectors.
        if properties.isEmoji && scalar.value > 0x238C { return true }
        return scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value)
    }

    // MARK: - Sentences

    /// Words after which a period ends no sentence.
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "etc", "e.g", "i.e", "u.s", "u.k", "no", "fig", "approx",
    ]

    /// The whole sentences of the speech text so far, and at the end the rest of it.
    private mutating func sentences(final: Bool) -> [String] {
        var out: [String] = []
        var start = speech.startIndex
        var index = speech.startIndex
        while index < speech.endIndex {
            let character = speech[index]
            let next = speech.index(after: index)
            if ".!?…؟".contains(character) {
                // Closing marks run on: "?!", "...", a quote or a bracket.
                var end = next
                while end < speech.endIndex, ".!?…؟\"'”’)]".contains(speech[end]) { end = speech.index(after: end) }
                // A sentence ends at a mark followed by a space, not inside "3.5" or "e.g.".
                if end < speech.endIndex, speech[end] == " ", !(character == "." && endsInAbbreviation(speech[start..<index])) {
                    let sentence = speech[start..<end].replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
                    if Self.speakable(sentence) { out.append(sentence) }
                    start = end
                    index = end
                    continue
                }
                index = end
                continue
            }
            index = next
        }
        speech = String(speech[start...])
        if final {
            let rest = speech.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
            if Self.speakable(rest) { out.append(rest) }
            speech = ""
        }
        return out
    }

    private func endsInAbbreviation(_ text: Substring) -> Bool {
        guard let word = text.split(separator: " ").last?.lowercased() else { return false }
        // A single letter, as an initial, or a known abbreviation.
        return (word.count == 1 && word.first?.isLetter == true) || Self.abbreviations.contains(word)
    }

    /// Whether `text` has anything to say: a letter or a digit.
    private static func speakable(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }
}
