// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import PDFKit
import UniformTypeIdentifiers

/// The text of a document, for a model that reads text: a PDF's through PDFKit, page by page;
/// Word, RTF, HTML and OpenDocument through macOS's own converters; Markdown, plain text, data and
/// code as they are.
enum DocumentText {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// The kinds of file it reads, as the pickers offer them.
    static let types: [UTType] = [
        .pdf, .rtf, .rtfd, .html, .plainText, .text, .sourceCode, .json, .xml, .commaSeparatedText, .yaml,
        UTType("net.daringfireball.markdown"), UTType("org.openxmlformats.wordprocessingml.document"),
        UTType("com.microsoft.word.doc"), UTType("org.oasis-open.opendocument.text"),
    ].compactMap { $0 }

    /// Whether it reads the file at `url`, by its kind; a file of no known kind is tried as text.
    static func reads(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return true }
        if type.conforms(to: .image) || type.conforms(to: .audiovisualContent) || type.conforms(to: .archive) { return false }
        return true
    }

    /// The text of the file at `url`, headed by its name.
    static func text(of url: URL) throws -> String {
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        let body: String
        if type?.conforms(to: .pdf) == true {
            guard let document = PDFDocument(url: url) else { throw Failure(errorDescription: "“\(name)” isn’t a PDF that can be opened.") }
            var pages: [String] = []
            for index in 0..<document.pageCount {
                let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !text.isEmpty { pages.append("--- Page \(index + 1) ---\n\n\(text)") }
            }
            guard !pages.isEmpty else {
                throw Failure(errorDescription: "“\(name)” has no text to read; a scanned PDF needs text recognition first.")
            }
            body = pages.joined(separator: "\n\n")
        } else if let type, [UTType.rtf, .rtfd, .html].contains(where: type.conforms(to:)) || Self.wordTypes.contains(type.identifier) {
            let attributed = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
            body = attributed.string
        } else {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
                  !data.prefix(4096).contains(0)
            else { throw Failure(errorDescription: "“\(name)” isn’t a text document.") }
            body = text
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Failure(errorDescription: "“\(name)” has no text.") }
        return "# \(name)\n\n\(trimmed)\n"
    }

    private static let wordTypes: Set<String> = [
        "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "org.oasis-open.opendocument.text",
    ]

    /// About how many tokens `text` takes: four characters a token, as for English prose.
    static func tokens(_ text: String) -> Int { max(1, text.utf8.count / 4) }
}
