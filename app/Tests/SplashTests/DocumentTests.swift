// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.

import AppKit
import CoreText
import Foundation
import Testing

@testable import Splash

/// Documents: their text, from each kind of file; a project's, kept and given to its chats within
/// the budget; and a chat's, attached as text.
@MainActor
struct DocumentTests {
    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "documents-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A one-page PDF that says `text`, drawn with Core Text.
    static func pdf(_ text: String, at url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 14)]))
        context.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
    }

    @Test func eachKindOfDocumentGivesItsText() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let words = "The quarterly budget is 42 thousand dollars."
        let rich = NSAttributedString(string: words, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        let range = NSRange(location: 0, length: rich.length)
        try words.write(to: folder.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        try "# Plan\n\n\(words)".write(to: folder.appending(path: "plan.md"), atomically: true, encoding: .utf8)
        try "<html><body><h1>Report</h1><p>\(words)</p></body></html>".write(to: folder.appending(path: "page.html"), atomically: true, encoding: .utf8)
        try rich.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            .write(to: folder.appending(path: "memo.rtf"))
        try rich.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            .write(to: folder.appending(path: "memo.docx"))
        try Self.pdf(words, at: folder.appending(path: "budget.pdf"))
        for name in ["notes.txt", "plan.md", "page.html", "memo.rtf", "memo.docx", "budget.pdf"] {
            let text = try DocumentText.text(of: folder.appending(path: name))
            #expect(text.hasPrefix("# \(name)\n\n"), "\(name)")
            #expect(text.contains("42 thousand dollars"), "\(name): \(text)")
        }
        #expect(try DocumentText.text(of: folder.appending(path: "budget.pdf")).contains("--- Page 1 ---"))
        // Not text: refused, with why.
        try Data([0, 1, 2, 3, 0, 255]).write(to: folder.appending(path: "blob.bin"))
        #expect(throws: DocumentText.Failure.self) { try DocumentText.text(of: folder.appending(path: "blob.bin")) }
        #expect(!DocumentText.reads(URL(filePath: "/tmp/photo.png")))
        #expect(DocumentText.tokens(String(repeating: "a", count: 4000)) == 1000)
    }

    @Test func aProjectKeepsItsDocumentsAsText() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ProjectStore(folder: folder.appending(path: "Projects"), defaults: .kept(in: folder))
        let project = store.create(name: "Budget")
        try "Line one.".write(to: folder.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try "Line two.".write(to: folder.appending(path: "b.md"), atomically: true, encoding: .utf8)
        try "Again.".write(to: folder.appending(path: "a.rtf.txt"), atomically: true, encoding: .utf8)
        try Data([0, 0, 0]).write(to: folder.appending(path: "c.bin"))
        let failed = await store.addDocuments([folder.appending(path: "a.txt"), folder.appending(path: "b.md"),
                                               folder.appending(path: "c.bin")], to: project.id)
        #expect(failed.count == 1)
        let documents = try #require(store.project(project.id).documents)
        #expect(documents.map(\.name) == ["a.txt", "b.md"])
        #expect(documents.map(\.text) == ["a.md", "b.md"])
        let place = store.place(of: project.id)
        #expect(place.documents.map(\.name) == ["a.txt", "b.md"])
        #expect(try String(contentsOf: place.documents[0].url, encoding: .utf8) == "# a.txt\n\nLine one.\n")
        // Baby Blue's folder for the project holds them, inside where its chats work.
        #expect(place.documents[0].url.path.hasPrefix(place.directory.path))
        // The same name again gets one of its own.
        _ = await store.addDocuments([folder.appending(path: "a.txt")], to: project.id)
        #expect(store.project(project.id).documents?.last?.text == "a 2.md")
        store.removeDocument(documents[0].id, from: project.id)
        #expect(store.project(project.id).documents?.map(\.text) == ["b.md", "a 2.md"])
        #expect(!FileManager.default.fileExists(atPath: place.documents[0].url.path))
        // Read again from its file.
        #expect(ProjectStore(folder: folder.appending(path: "Projects"), defaults: .kept(in: folder))
            .project(project.id).documents?.count == 2)
    }

    @Test func documentsGoWholeWithinTheBudgetAndAreListedPastIt() {
        let url = URL(filePath: "/tmp/x.md")
        let documents = [AgentDocument(name: "big.pdf", url: url, tokens: 9000), AgentDocument(name: "small.txt", url: url, tokens: 100),
                         AgentDocument(name: "mid.docx", url: url, tokens: 2000)]
        #expect(AgentService.documentBudget(10000) == 3000)
        #expect(AgentService.documentBudget(nil) == 9830)
        let (whole, listed) = AgentService.budgeted(documents, budget: 3000)
        #expect(whole.map(\.name) == ["small.txt", "mid.docx"])
        #expect(listed.map(\.name) == ["big.pdf"])
        #expect(AgentService.listing(listed).contains("- big.pdf: /tmp/x.md (about 9000 tokens)"))
    }

    @Test func aProjectsChatGetsItsDocuments() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let projects = ProjectStore(folder: folder.appending(path: "Projects"), defaults: .kept(in: folder))
        let project = projects.create(name: "Budget")
        try "Short note.".write(to: folder.appending(path: "note.txt"), atomically: true, encoding: .utf8)
        try String(repeating: "Long report text. ", count: 3000).write(to: folder.appending(path: "report.txt"), atomically: true, encoding: .utf8)
        _ = await projects.addDocuments([folder.appending(path: "note.txt"), folder.appending(path: "report.txt")], to: project.id)
        // A context of 40K tokens: 12K for documents, which the 13K-token report is past.
        let target = ChatTarget(url: URL(string: "http://127.0.0.1:8000")!, model: "Org/Model", acceptsImages: false, effort: "", context: 40000)
        let deltas = try await service.reply(to: UUID(), history: [ChatMessage(role: .user, text: "Sum it up")], with: target,
                                             files: folder, again: false, place: projects.place(of: project.id))
        for try await _ in deltas {}
        let prompt = try #require(OpenCodeAgentTests.requests(in: folder).first { ($0["path"] as? String)?.hasSuffix("/prompt") == true }?["body"] as? [String: Any])
        let files = (prompt["files"] as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String }
        #expect(files.count == 1 && files.first?.hasSuffix("/note.md") == true)
        let text = try #require(prompt["text"] as? String)
        #expect(text.contains("- report.txt: ") && text.contains("report.md (about"))
        #expect(text.hasSuffix("Sum it up"))
    }

    @Test func aChatsDocumentGoesAsText() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = "# memo.docx\n\nMeet at noon.\n"
        let attachment = Attachment(kind: .document, type: "text/markdown", bytes: text.utf8.count, name: "memo.docx")
        #expect(attachment.file.hasSuffix(".md"))
        #expect(attachment.write(Data(text.utf8), in: folder))
        // A model that reads text alone takes it: no problem to report.
        #expect(AppState.attachmentProblem([attachment], vision: false, limits: nil) == nil)
        // The direct path sends it as text, with the message.
        let body = try ChatClient.body([ChatMessage(role: .user, text: "When?", attachments: [attachment])], effort: "", vision: false, files: folder)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let content = try #require((json["messages"] as? [[String: Any]])?.first?["content"] as? String)
        #expect(content == "\(text)\n\nWhen?")
    }
}

/// Images through the agent: to a model that sees them, as files; none to one that doesn't.
@MainActor
struct AgentImageTests {
    @Test func anImageGoesToAModelThatSeesIt() async throws {
        let (service, folder) = try OpenCodeAgentTests.service()
        defer { service.stop(); try? FileManager.default.removeItem(at: folder) }
        let image = Attachment(kind: .image, type: "image/png", bytes: 4)
        #expect(image.write(Data([0x89, 0x50, 0x4E, 0x47]), in: folder))
        let question = ChatMessage(role: .user, text: "What is in this picture?", attachments: [image])
        func sentFiles(seeing: Bool) async throws -> [String] {
            let target = ChatTarget(url: URL(string: "http://127.0.0.1:8000")!, model: "Org/Model", acceptsImages: seeing, effort: "")
            for try await _ in try await service.reply(to: UUID(), history: [question], with: target, files: folder, again: false) {}
            let prompts = OpenCodeAgentTests.requests(in: folder).filter { ($0["path"] as? String)?.hasSuffix("/prompt") == true }
            return ((prompts.last?["body"] as? [String: Any])?["files"] as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String }
        }
        let seen = try await sentFiles(seeing: true)
        #expect(seen.count == 1 && seen.first?.hasSuffix(".png") == true)
        #expect(try await sentFiles(seeing: false).isEmpty)
    }
}
