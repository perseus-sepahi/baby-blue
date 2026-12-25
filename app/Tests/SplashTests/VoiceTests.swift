// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import CryptoKit
import Foundation
import Testing

@testable import Splash

// MARK: - Speech text

struct SpeechTextTests {
    @Test func mathIsSaidNotSpelled() {
        let sentences = SpeechText.sentences(of: #"""
            Newton's law, $F = ma$, in a fluid.

            $$
            \rho\left(\frac{\partial \mathbf{u}}{\partial t}\right) = -\nabla p
            $$

            Here $\rho$ is the density and \(x^2 + y^2 = r^2\) a circle; it costs $5 and $10.
            $$\nabla \cdot \mathbf{u} = 0$$
            """#)
        #expect(sentences == ["Newton's law, F equals m a, in a fluid.", "Equation on screen.",
                              "Here rho is the density and x squared plus y squared equals r squared a circle; it costs 5 and 10.",
                              "Equation on screen."], "\(sentences)")
        #expect(SpeechText.spoken(math: #"\frac{1}{2} m v^2"#) == "1 over 2 m v squared")
        #expect(SpeechText.spoken(math: #"\sum_{i=1}^{n} \frac{\partial^2 f}{\partial x_i^2} \leq \int_0^\infty e^{-t^2} dt"#) == "an equation")
    }

    @Test func longSentencesAreReadInPiecesShortOnesWhole() {
        #expect(SpeechText.pieces(of: "Yep, I'm right here, loud and clear.") == ["Yep, I'm right here, loud and clear."])
        #expect(SpeechText.pieces(of: "You can ask me anything — writing, code, analysis, questions about files in your workspace, or whatever else you'd like help with.")
                == ["You can ask me anything —", "writing, code, analysis,", "questions about files in your workspace,", "or whatever else you'd like help with."])
        // No pause in it: cut at a word, before "and" near its middle.
        let plain = "The parser reads every file in the folder one line at a time and writes what it finds into a table the report uses later on today"
        let pieces = SpeechText.pieces(of: plain)
        #expect(pieces.count == 2 && pieces[1].hasPrefix("and writes"))
        #expect(pieces.joined(separator: " ") == plain)
        for piece in pieces { #expect(piece.split(separator: " ").count <= SpeechText.longest) }
    }

    @Test func markdownBecomesWhatAVoiceReads() {
        let markdown = """
        # Results

        I read **the report** and the [annual summary](https://example.com/a). Sales grew 3.5% in Q4 🎉.

        - First, the `git` log
        - Then the tests

        ```swift
        let a = 1. Not read.
        ```

        | Name | Sales |
        |------|-------|
        | Ada  | 10    |

        See https://example.com for more, e.g. the charts. Done!
        """
        #expect(SpeechText.sentences(of: markdown) == [
            "Results.",
            "I read the report and the annual summary.",
            "Sales grew 3.5% in Q4.",
            "First, the git log.",
            "Then the tests.",
            "Code on screen.",
            "Table on screen.",
            "See a link for more, e.g. the charts.",
            "Done!",
        ])
    }

    @Test func sentencesComeAsSoonAsTheyAreWhole() {
        var text = SpeechText()
        #expect(text.feed("Hello there. How ar") == ["Hello there."])
        #expect(text.feed("e you? I'm fi") == ["How are you?"])
        // A period that may be a decimal waits for what follows.
        #expect(text.feed("ne. Pi is 3.") == ["I'm fine."])
        #expect(text.feed("14 today.") == [])
        #expect(text.finish() == ["Pi is 3.14 today."])
    }

    @Test func aCodeFenceSplitAcrossPiecesIsNotRead() {
        var text = SpeechText()
        #expect(text.feed("Here it is:\n``") == [])
        // The fence's opening is known once its line ends; nothing inside it is read.
        #expect(text.feed("`python\nprint('hi. there')\n``") == ["Here it is: Code on screen."])
        #expect(text.feed("`\nThat's all.\n") == ["That's all."])
        #expect(text.finish() == [])
    }

    @Test func longCodeAndLinksAreNotSpelledOut() {
        #expect(SpeechText.inline("Run `swift build -c release --product fluidaudiocli` now") == "Run code now")
        #expect(SpeechText.inline("![chart](a.png) Done ✅") == "Done")
        #expect(SpeechText.inline("Use snake_case and _emphasis_ here") == "Use snake_case and emphasis here")
    }
}

// MARK: - Voice models

@MainActor
struct VoiceModelsTests {
    /// A manifest of `contents`, served from `source` as file:// addresses, with a Kokoro voice's
    /// JSON among them.
    static func manifest(_ contents: [String: Data], source: URL, voice: Data? = nil, wrongHash: String? = nil) throws -> VoiceManifest {
        var files: [[String: Any]] = []
        for (path, data) in contents.sorted(by: { $0.key < $1.key }) {
            let url = source.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            let hash = path == wrongHash ? String(repeating: "0", count: 64) : SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            files.append(["url": url.absoluteString, "path": path, "size": data.count, "sha256": hash])
        }
        if let voice {
            let url = source.appending(path: "voices/af_test.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try voice.write(to: url)
            files.append(["url": url.absoluteString, "path": "kokoro-82m-coreml/ANE/af_test.bin", "size": voice.count,
                          "sha256": SHA256.hash(data: voice).map { String(format: "%02x", $0) }.joined(), "convert": "kokoroVoice"])
        }
        let bytes = files.reduce(0) { $0 + ($1["size"] as! Int) }
        let json: [String: Any] = ["version": 1, "packs": ["english-speak": ["title": "English voices", "files": files, "bytes": bytes]]]
        return try JSONDecoder().decode(VoiceManifest.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// A Kokoro voice pack as the repo's voices/<name>.json holds it: rows "1"…"510" of 256 numbers.
    static var voiceJSON: Data {
        let rows = Dictionary(uniqueKeysWithValues: (1...510).map { (String($0), [Double](repeating: 0.25, count: 256)) })
        return try! JSONSerialization.data(withJSONObject: rows)
    }

    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "babyblue-voice-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test func aPackDownloadsChecksItsFilesAndIsReady() async throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = ["kokoro-82m-coreml/ANE/vocab.json": Data("{\"a\":1}".utf8),
                        "kokoro/G2PEncoder.mlmodelc/weights/weight.bin": Data(repeating: 7, count: 300_000)]
        let manifest = try Self.manifest(contents, source: root.appending(path: "source"), voice: Self.voiceJSON)
        let models = VoiceModels(folder: root.appending(path: "Voice"), manifest: manifest)
        #expect(models.state(.englishSpeak) == .missing)
        try await models.download(.englishSpeak)
        #expect(models.state(.englishSpeak) == .ready)
        let pack = models.directory(.englishSpeak)
        #expect(try Data(contentsOf: pack.appending(path: "kokoro/G2PEncoder.mlmodelc/weights/weight.bin")).count == 300_000)
        // The voice's JSON became the flat fp32 pack FluidAudio loads: 510 × 256 floats.
        #expect(try Data(contentsOf: pack.appending(path: "kokoro-82m-coreml/ANE/af_test.bin")).count == 510 * 256 * 4)
        // Known as ready by a fresh look, as at the next launch; gone once removed.
        #expect(VoiceModels(folder: root.appending(path: "Voice"), manifest: manifest).state(.englishSpeak) == .ready)
        #expect(models.bytesOnDisk(.englishSpeak) > 300_000)
        models.remove(.englishSpeak)
        #expect(models.state(.englishSpeak) == .missing)
        #expect(!FileManager.default.fileExists(atPath: pack.path))
    }

    @Test func aFileThatIsNotWhatTheManifestSaysIsNotKept() async throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try Self.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8), "kokoro/bad.json": Data("{}".utf8)],
                                         source: root.appending(path: "source"), wrongHash: "kokoro/bad.json")
        let models = VoiceModels(folder: root.appending(path: "Voice"), manifest: manifest)
        await #expect(throws: (any Error).self) { try await models.download(.englishSpeak) }
        guard case .failed(let why) = models.state(.englishSpeak) else { Issue.record("not failed"); return }
        #expect(why.contains("kokoro/bad.json"))
        #expect(!FileManager.default.fileExists(atPath: models.directory(.englishSpeak).path))
        #expect(!FileManager.default.fileExists(atPath: VoiceModels.staging(.englishSpeak, in: models.folder).appending(path: "kokoro/bad.json").path))
    }

    @Test func aDownloadGoesOnFromWhatAnEarlierOneFetched() async throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source")
        let manifest = try Self.manifest(["a/one.bin": Data(repeating: 1, count: 1000), "a/two.bin": Data(repeating: 2, count: 1000)], source: source)
        let folder = root.appending(path: "Voice")
        // An earlier try fetched one.bin; its source is gone now, so only a kept copy can serve it.
        let staged = VoiceModels.staging(.englishSpeak, in: folder).appending(path: "a/one.bin")
        try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1000).write(to: staged)
        try FileManager.default.removeItem(at: source.appending(path: "a/one.bin"))
        let models = VoiceModels(folder: folder, manifest: manifest)
        try await models.download(.englishSpeak)
        #expect(models.state(.englishSpeak) == .ready)
    }

    @Test func theShippedManifestPinsEveryFile() {
        let pack = try! #require(VoiceManifest.bundled.packs["english-speak"])
        #expect(pack.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 })
        #expect(pack.files.allSatisfy { $0.url.absoluteString.contains("/resolve/2a6fab11d9a58509115c37b56a82a1b3357893b9/") })
        #expect(pack.voices?.count == 15 && pack.voices?.first == "af_heart")
        #expect(pack.bytes == pack.files.reduce(0) { $0 + $1.size })
    }

    @Test func packsThisVersionDoesNotUseAreLetGoAtLaunch() async throws {
        let root = Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try Self.manifest(["kokoro/vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        let folder = root.appending(path: "Voice")
        try await VoiceModels(folder: folder, manifest: manifest).download(.englishSpeak)
        let manager = FileManager.default
        // The Persian packs of earlier versions, one half downloaded, and hearing downloaded for
        // an earlier manifest (Parakeet v3).
        for name in ["persian-speak", "persian-hear.partial", "english-hear"] {
            try manager.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appending(path: name).appending(path: "model.bin"))
        }
        try "an earlier digest".write(to: folder.appending(path: "english-hear/.complete"), atomically: true, encoding: .utf8)
        // Half of this version's download, which goes on later, and a folder of the user's own.
        try manager.createDirectory(at: folder.appending(path: "talk.partial"), withIntermediateDirectories: true)
        try manager.createDirectory(at: folder.appending(path: "mine"), withIntermediateDirectories: true)

        let models = VoiceModels(folder: folder, manifest: manifest)
        #expect(models.state(.englishSpeak) == .ready)
        for gone in ["persian-speak", "persian-hear.partial", "english-hear"] {
            #expect(!manager.fileExists(atPath: folder.appending(path: gone).path), "\(gone)")
        }
        #expect(manager.fileExists(atPath: folder.appending(path: "talk.partial").path))
        #expect(manager.fileExists(atPath: folder.appending(path: "mine").path))
        #expect(manager.fileExists(atPath: models.directory(.englishSpeak).path))
    }
}

// MARK: - Speaker

/// Synthesizes a sentence as one piece of as many samples as it has characters, at once.
final class FakeSynthesizer: SpeechSynthesizer, @unchecked Sendable {
    let sampleRate: Double = 24_000
    private let lock = NSLock()
    private var _spoken: [String] = []
    private var _voices: [String] = []
    var spoken: [String] { lock.withLock { _spoken } }
    /// The voice of each sentence spoken.
    var voices: [String] { lock.withLock { _voices } }
    private var _prepared: [String] = []
    /// The voices loaded ahead.
    var prepared: [String] { lock.withLock { _prepared } }

    func prepare(voice: String) async throws {
        lock.withLock { _prepared.append(voice) }
    }

    func audio(for sentence: String, voice: String, speed: Float) -> AsyncThrowingStream<[Float], any Error> {
        lock.withLock { _spoken.append(sentence); _voices.append(voice) }
        return AsyncThrowingStream { continuation in
            continuation.yield([Float](repeating: 0, count: sentence.count))
            continuation.finish()
        }
    }

    func unload() async {}
}

/// Hears nothing until told to: `hear` plays the oldest piece.
@MainActor
final class FakeOutput: AudioOutput {
    var queued = 0
    var heard: () -> Void = {}
    private(set) var played: [Int] = []

    func play(_ samples: [Float]) throws {
        queued += 1
        played.append(samples.count)
    }

    func hear() {
        guard queued > 0 else { return }
        queued -= 1
        heard()
    }

    func stopPlayback() { queued = 0 }
}

@MainActor
struct SpeakerTests {
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func aReadingIsPreparedUntilItsFirstPieceIsHeardAndLongSentencesComeInPieces() async throws {
        let synthesizer = FakeSynthesizer()
        let output = FakeOutput()
        let speaker = Speaker(synthesizer: synthesizer, voice: "af_heart", speed: 1, output: output)
        var told = 0
        speaker.onSounding = { told += 1 }
        let id = UUID()
        speaker.start(id)
        // Started, nothing to say yet: prepared, not sounding.
        await settle()
        #expect(speaker.speaking == id && !speaker.sounding)
        speaker.push(["I'm an AI assistant, specifically the model Qwen4 from OpenUncensored, served by Splash, and I run privately right here on your Mac."])
        speaker.finish()
        await settle()
        #expect(speaker.sounding && told == 1)
        #expect(synthesizer.spoken.first == "I'm an AI assistant,")
        #expect(synthesizer.spoken.count == 2)
        for _ in 0..<6 { output.hear(); await settle() }
        #expect(synthesizer.spoken == ["I'm an AI assistant,", "specifically the model Qwen4 from OpenUncensored,", "served by Splash,",
                                       "and I run privately right here on your Mac."])
        #expect(speaker.speaking == nil && !speaker.sounding && told == 2)
        // Loading ahead loads the speaker's voice.
        speaker.warm()
        for _ in 0..<40 { await Task.yield() }
        #expect(synthesizer.prepared == ["af_heart"])
    }

    @Test func theSilenceAroundAPieceIsCutToItsPause() {
        let rate = 1000.0
        // 300 ms silent, 500 ms heard, 500 ms silent.
        let samples = [Float](repeating: 0, count: 300) + [Float](repeating: 0.2, count: 500) + [Float](repeating: 0.001, count: 500)
        let cut = Speaker.trimmed(samples, rate: rate, from: true, pause: Speaker.pause(after: "Served by Splash,"))
        #expect(cut.count == 40 + 500 + 120)
        #expect(Speaker.trimmed(samples, rate: rate, from: false, pause: Speaker.pause(after: "Done.")).count == 300 + 500 + 350)
        #expect(Speaker.trimmed(samples, rate: rate, from: true, pause: nil).count == 40 + 500 + 500)
        // Heard nowhere: as it was.
        #expect(Speaker.trimmed([Float](repeating: 0, count: 50), rate: rate, from: true, pause: 0.1).count == 50)
    }

    @Test func aMessageIsReadInOrderTwoSentencesAheadOfWhatIsHeard() async throws {
        let synthesizer = FakeSynthesizer()
        let output = FakeOutput()
        let speaker = Speaker(synthesizer: synthesizer, voice: "af_heart", speed: 1, output: output)
        let id = UUID()
        speaker.speak("One. Two. Three. Four.", as: id)
        await settle()
        #expect(speaker.speaking == id)
        // Two synthesized and queued; the third waits for the first to be heard.
        #expect(synthesizer.spoken == ["One.", "Two."])
        output.hear()
        await settle()
        #expect(synthesizer.spoken == ["One.", "Two.", "Three."])
        for _ in 0..<3 { output.hear(); await settle() }
        #expect(synthesizer.spoken == ["One.", "Two.", "Three.", "Four."])
        output.hear()
        await settle()
        #expect(speaker.speaking == nil)
    }

    @Test func sentencesPushedAsAReplyStreamsAreReadAndHeldWhileTheServerReads() async throws {
        let synthesizer = FakeSynthesizer()
        let output = FakeOutput()
        let speaker = Speaker(synthesizer: synthesizer, voice: "af_heart", speed: 1, output: output)
        let id = UUID()
        speaker.start(id)
        speaker.held = true
        speaker.push(["First."])
        await settle()
        #expect(synthesizer.spoken.isEmpty)
        speaker.held = false
        await settle()
        #expect(synthesizer.spoken == ["First."])
        output.hear()
        await settle()
        // Not finished: it waits for more, still reading.
        #expect(speaker.speaking == id)
        speaker.push(["Second."])
        speaker.finish()
        await settle()
        output.hear()
        await settle()
        #expect(synthesizer.spoken == ["First.", "Second."])
        #expect(speaker.speaking == nil)
    }

    @Test func stopEndsReadingAtOnceAndANewReadingStartsClean() async throws {
        let synthesizer = FakeSynthesizer()
        let output = FakeOutput()
        let speaker = Speaker(synthesizer: synthesizer, voice: "af_heart", speed: 1, output: output)
        let id = UUID()
        speaker.speak("One. Two. Three.", as: id)
        await settle()
        speaker.stop()
        await settle()
        #expect(speaker.speaking == nil && output.queued == 0)
        // The same message again reads from its start, once.
        speaker.speak("Again.", as: id)
        await settle()
        #expect(synthesizer.spoken.suffix(1) == ["Again."])
        output.hear()
        await settle()
        #expect(speaker.speaking == nil)
        #expect(synthesizer.spoken.filter { $0 == "Three." }.isEmpty)
    }
}

// MARK: - Live (real Kokoro, only with BABY_BLUE_LIVE_VOICE)

@MainActor
struct LiveVoiceTests {
    nonisolated static let environment = ProcessInfo.processInfo.environment

    /// Downloads the English pack into BABY_BLUE_LIVE_VOICE (a folder kept between runs), checks every
    /// file, and has Kokoro speak from it offline, in each voice's accent.
    @Test(.enabled(if: environment["BABY_BLUE_LIVE_VOICE"] != nil))
    func kokoroSpeaksFromTheCheckedPackOffline() async throws {
        let models = VoiceModels(folder: URL(filePath: Self.environment["BABY_BLUE_LIVE_VOICE"]!, directoryHint: .isDirectory))
        let started = ContinuousClock.now
        try await models.download(.englishSpeak)
        print("LIVE pack ready after \(ContinuousClock.now - started)")
        let kokoro = KokoroSynthesizer(directory: models.directory(.englishSpeak))
        for voice in ["af_heart", "bm_george"] {
            let start = ContinuousClock.now
            var samples: [Float] = []
            for try await piece in kokoro.audio(for: "Hello! I'm Baby Blue, running entirely on this Mac.", voice: voice, speed: 1) {
                samples += piece
            }
            let seconds = Double(samples.count) / kokoro.sampleRate
            let loudness = (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot()
            print("LIVE \(voice): \(String(format: "%.2f", seconds)) s of audio in \(ContinuousClock.now - start), rms \(loudness)")
            #expect(seconds > 1.5 && seconds < 6)
            #expect(loudness > 0.01)
        }
        await kokoro.unload()
    }
}

// MARK: - The voice in the app

@MainActor
struct VoiceServiceTests {
    func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }

    func service(ready: Bool) async throws -> (VoiceService, FakeSynthesizer, FakeOutput, URL) {
        let root = VoiceModelsTests.folder()
        let manifest = try VoiceModelsTests.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        let models = VoiceModels(folder: root.appending(path: "Voice"), manifest: manifest)
        if ready { try await models.download(.englishSpeak) }
        let synthesizer = FakeSynthesizer()
        let output = FakeOutput()
        let defaults = UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!
        let voice = VoiceService(folder: models.folder, defaults: defaults, models: models,
                                 synthesizer: { _ in synthesizer }, output: { output })
        return (voice, synthesizer, output, root)
    }

    @Test func theFirstReadingAsksBeforeTheVoicesDownloadThenReads() async throws {
        let (voice, synthesizer, _, root) = try await service(ready: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        voice.toggle(id, text: "Hello there. Bye.")
        #expect(voice.offered == .englishSpeak)
        #expect(synthesizer.spoken.isEmpty)
        voice.acceptOffer()
        try await waitFor(voice.offered == nil, "downloaded")
        await settle()
        #expect(voice.models.state(.englishSpeak) == .ready)
        #expect(voice.speaking == id)
        #expect(synthesizer.spoken == ["Hello there.", "Bye."])
        // The speaker button again: it stops.
        voice.toggle(id, text: "Hello there. Bye.")
        #expect(voice.speaking == nil)
    }

    @Test func declinedTheOfferNothingIsRead() async throws {
        let (voice, synthesizer, _, root) = try await service(ready: false)
        defer { try? FileManager.default.removeItem(at: root) }
        voice.toggle(UUID(), text: "Hello.")
        voice.declineOffer()
        await settle()
        #expect(voice.offered == nil && voice.speaking == nil && synthesizer.spoken.isEmpty)
    }

    @Test func aReplyIsReadAsItStreamsWhenRepliesAreReadAloud() async throws {
        let (voice, synthesizer, output, root) = try await service(ready: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var changes: [UUID?] = []
        voice.speakingChanged = { changes.append($0) }
        let id = UUID()
        // Off: nothing is read.
        voice.replyStarted(id)
        voice.replyText(id, "Not read. ")
        #expect(voice.speaking == nil)
        voice.readAloud = true
        voice.replyStarted(id)
        voice.serverReading = true
        voice.replyText(id, "First sentence. Sec")
        await settle()
        // Held while the server reads a prompt.
        #expect(synthesizer.spoken.isEmpty)
        voice.serverReading = false
        await settle()
        #expect(synthesizer.spoken == ["First sentence."])
        voice.replyText(id, "ond one")
        voice.replyEnded(id, stopped: false)
        await settle()
        output.hear()
        await settle()
        #expect(synthesizer.spoken == ["First sentence.", "Second one"])
        output.hear()
        await settle()
        #expect(voice.speaking == nil)
        // Read, heard, done.
        #expect(changes == [id, id, nil])
    }

    // Reading every reply is off until Settings turns it on, whatever an earlier version kept; and it stays as set.
    @Test func repliesAreReadOnlyWhenTheSettingIsOn() async throws {
        let root = VoiceModelsTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try VoiceModelsTests.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        let models = VoiceModels(folder: root.appending(path: "Voice"), manifest: manifest)
        try await models.download(.englishSpeak)
        let suite = "babyblue-voice-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "voice.readAloud")
        let synthesizer = FakeSynthesizer()
        func made() -> VoiceService {
            VoiceService(folder: models.folder, defaults: defaults, models: models, synthesizer: { _ in synthesizer }, output: { FakeOutput() })
        }
        let voice = made()
        #expect(!voice.readAloud)
        let id = UUID()
        voice.replyStarted(id)
        voice.replyText(id, "Not read. ")
        voice.replyEnded(id, stopped: false)
        await settle()
        #expect(voice.speaking == nil && synthesizer.spoken.isEmpty)
        // The speaker button reads it all the same.
        voice.toggle(id, text: "Read when asked.")
        await settle()
        #expect(synthesizer.spoken == ["Read when asked."])
        voice.stop()
        voice.readAloud = true
        #expect(made().readAloud)
    }

    @Test func aStoppedReplyStopsBeingRead() async throws {
        let (voice, _, _, root) = try await service(ready: true)
        defer { try? FileManager.default.removeItem(at: root) }
        voice.readAloud = true
        let id = UUID()
        voice.replyStarted(id)
        voice.replyText(id, "One. Two. ")
        await settle()
        #expect(voice.speaking == id)
        voice.replyEnded(id, stopped: true)
        #expect(voice.speaking == nil)
    }
}

extension LiveVoiceTests {
    /// What a voice says, heard back: Kokoro by Parakeet, every pack downloaded into
    /// BABY_BLUE_LIVE_VOICE as the app downloads them. No microphone.
    @Test(.enabled(if: environment["BABY_BLUE_LIVE_VOICE"] != nil))
    func whatBabyBlueSaysItHearsBack() async throws {
        let models = VoiceModels(folder: URL(filePath: Self.environment["BABY_BLUE_LIVE_VOICE"]!, directoryHint: .isDirectory))
        for pack in VoicePack.allCases { try await models.download(pack) }
        func spoken(_ voice: any SpeechSynthesizer, _ text: String, as name: String) async throws -> [Float] {
            var samples: [Float] = []
            for try await piece in voice.audio(for: text, voice: name, speed: 1) { samples += piece }
            // 24 kHz to 16 kHz, as the hearers take it.
            return stride(from: 0.0, to: Double(samples.count - 1), by: 1.5).map { position in
                let index = Int(position), fraction = Float(position - Double(index))
                return samples[index] * (1 - fraction) + samples[index + 1] * fraction
            }
        }
        let english = "Hello! I'm Baby Blue. I read the annual report, and sales grew by eighteen percent."
        let parakeet = ParakeetHearer(directory: models.directory(.englishHear))
        let start = ContinuousClock.now
        let heard = try await parakeet.text(of: try await spoken(KokoroSynthesizer(directory: models.directory(.englishSpeak)), english, as: "af_heart"))
        print("LIVE Parakeet (\(ContinuousClock.now - start)): \(heard)")
        #expect(heard.lowercased().contains("annual report") && heard.lowercased().contains("baby blue"))
        await parakeet.unload()
    }
}

// MARK: - The voices offered

@MainActor
struct VoiceChoiceTests {
    @Test func theVoicesAreTheBestTwoOfEachAccentAndSex() {
        let voices = VoiceService.englishVoices
        #expect(voices.count == 8 && Set(voices.map(\.id)).count == 8)
        for accent in ["American", "British"] {
            for woman in [true, false] {
                #expect(voices.filter { $0.accent == accent && $0.woman == woman }.count == 2, "\(accent) \(woman)")
            }
        }
        // Kokoro's own names say the same: a, b for the accent, f, m for the sex.
        for voice in voices {
            #expect(voice.id.hasPrefix(voice.accent == "American" ? "a" : "b"))
            #expect(voice.id.dropFirst().hasPrefix(voice.woman ? "f" : "m"))
        }
        #expect(voices.contains { $0.id == VoiceService.defaultVoice })
    }

    @Test func eachVoicePlaysItsOwnSampleAndAPressAgainStopsIt() async throws {
        let (voice, synthesizer, _, root) = try await VoiceServiceTests().service(ready: true)
        defer { try? FileManager.default.removeItem(at: root) }
        voice.toggleSample("bf_emma")
        #expect(voice.sampling == "bf_emma")
        await VoiceServiceTests().settle()
        #expect(synthesizer.spoken.first == "Hi, I'm Emma.")
        #expect(synthesizer.voices.first == "bf_emma")
        // Hearing a voice doesn't choose it.
        #expect(voice.voice == VoiceService.defaultVoice)
        // Another voice's button plays that one instead; its button again stops it.
        voice.toggleSample("bm_george")
        #expect(voice.sampling == "bm_george")
        voice.toggleSample("bm_george")
        #expect(voice.sampling == nil && voice.speaking == nil)
        // A reply read aloud is not a sample.
        voice.toggle(UUID(), text: "A reply.")
        #expect(voice.speaking != nil && voice.sampling == nil)
    }

    @Test func theVoiceLoadsAheadOnlyOnceItIsDownloaded() async throws {
        let (missing, unused, _, first) = try await VoiceServiceTests().service(ready: false)
        defer { try? FileManager.default.removeItem(at: first) }
        missing.warm()
        #expect(missing.speaker == nil && unused.prepared.isEmpty)
        let (voice, synthesizer, _, root) = try await VoiceServiceTests().service(ready: true)
        defer { try? FileManager.default.removeItem(at: root) }
        voice.voice = "bm_george"
        voice.warm()
        await VoiceServiceTests().settle()
        #expect(synthesizer.prepared == ["bm_george"])
        // Clicked: prepared until heard.
        voice.toggle(UUID(), text: "One.")
        #expect(voice.preparing)
        await VoiceServiceTests().settle()
        #expect(!voice.preparing)
    }

    @Test func echoCancellationIsNotTriedWhereItFailedBefore() {
        let defaults = UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!
        #expect(TalkAudio(defaults: defaults, setup: "mic A; macOS 27; Baby Blue 0.8.13").triesEchoCancellation)
        defaults.set("mic A; macOS 27; Baby Blue 0.8.13", forKey: TalkAudio.failedKey)
        #expect(!TalkAudio(defaults: defaults, setup: "mic A; macOS 27; Baby Blue 0.8.13").triesEchoCancellation)
        // Another microphone, macOS or Baby Blue: tried again.
        #expect(TalkAudio(defaults: defaults, setup: "AirPods; macOS 27; Baby Blue 0.8.13").triesEchoCancellation)
        #expect(TalkAudio(defaults: defaults, setup: "mic A; macOS 27; Baby Blue 0.8.14").triesEchoCancellation)
    }

    @Test func aVoiceNoLongerOfferedFallsBackToTheDefaultAndPersianSettingsGo() {
        let defaults = UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!
        defaults.set("af_nova", forKey: "voice.english")
        defaults.set("male_news", forKey: "voice.persian")
        defaults.set("persian", forKey: "voice.hearing")
        let voice = VoiceService(folder: VoiceModelsTests.folder(), defaults: defaults)
        #expect(voice.voice == VoiceService.defaultVoice)
        #expect(defaults.object(forKey: "voice.persian") == nil && defaults.object(forKey: "voice.hearing") == nil)
        defaults.set("bm_george", forKey: "voice.english")
        #expect(VoiceService(folder: VoiceModelsTests.folder(), defaults: defaults).voice == "bm_george")
    }
}

// MARK: - Dictation

/// Hears "n" words for a piece of n seconds of non-silent samples, and keeps what it was given.
final class FakeHearer: Hearer, @unchecked Sendable {
    private let lock = NSLock()
    private var _heard: [Int] = []
    var heard: [Int] { lock.withLock { _heard } }

    func text(of samples: [Float]) async throws -> String {
        lock.withLock { _heard.append(samples.count) }
        let seconds = samples.filter { $0 != 0 }.count / 16_000
        return seconds == 0 ? "" : Array(repeating: "word", count: seconds).joined(separator: " ")
    }

    func unload() async {}
}

/// A microphone the test speaks into.
@MainActor
final class FakeMicrophone: SoundInput {
    private(set) var samples: HeardSamples?
    private(set) var stopped = false
    func start(into samples: HeardSamples) throws { self.samples = samples }
    func stop() { stopped = true }

    /// `seconds` of speech, or of silence.
    func say(_ seconds: Double, silent: Bool = false) {
        samples?.append([Float](repeating: silent ? 0 : 0.2, count: Int(seconds * 16_000)))
    }
}

@MainActor
struct ListenerTests {
    @Test func theTextGrowsAsTheUserSpeaksAndSettlesAtTheEnd() async throws {
        let hearer = FakeHearer(), microphone = FakeMicrophone()
        let listener = Listener(hearer: hearer, input: microphone, interval: .milliseconds(10))
        var updates: [String] = []
        listener.onText = { updates.append($0) }
        try listener.start()
        microphone.say(2)
        try await waitFor(listener.text == "word word", "the first two seconds heard")
        #expect(listener.level > 0)
        microphone.say(1)
        try await waitFor(listener.text == "word word word", "a third")
        microphone.say(1)
        let final = await listener.stop()
        #expect(final == "word word word word")
        #expect(microphone.stopped && !listener.listening)
        #expect(updates.last == final)
    }

    @Test func aLongStretchIsHeardInPiecesCutAtAPause() async throws {
        let hearer = FakeHearer(), microphone = FakeMicrophone()
        let listener = Listener(hearer: hearer, input: microphone, interval: .milliseconds(10))
        try listener.start()
        // 22 s of speech, a pause, 4 s more: past 25 s, cut at the pause.
        microphone.say(22)
        microphone.say(0.6, silent: true)
        microphone.say(4)
        try await waitFor(hearer.heard.contains { $0 >= 22 * 16_000 && $0 <= 23 * 16_000 }, "the first piece heard on its own")
        let final = await listener.stop()
        #expect(final.split(separator: " ").count == 26)
        // No piece heard was longer than 30 s.
        #expect(hearer.heard.allSatisfy { $0 <= 30 * 16_000 })
    }

    @Test func aPieceIsCutWhereItIsQuietest() {
        var samples = [Float](repeating: 0.3, count: 16_000 * 10)
        for index in (16_000 * 7)..<(16_000 * 7 + 8_000) { samples[index] = 0 }
        let cut = Listener.quietest(in: samples, after: 16_000 * 5)
        #expect(cut > 16_000 * 7 && cut < 16_000 * 7 + 8_000)
    }
}

@MainActor
struct DictationTests {
    func service(ready: Bool, permission: Bool) async throws -> (VoiceService, FakeMicrophone, FakeSynthesizer, URL) {
        let root = VoiceModelsTests.folder()
        let manifest = try VoiceModelsTests.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        // The one fake pack stands for each pack used here.
        let models = VoiceModels(folder: root.appending(path: "Voice"), manifest: VoiceManifest(version: 1, packs: [
            "english-speak": manifest.packs["english-speak"]!, "english-hear": manifest.packs["english-speak"]!,
        ]))
        if ready {
            try await models.download(.englishSpeak)
            try await models.download(.englishHear)
        }
        let microphone = FakeMicrophone(), synthesizer = FakeSynthesizer()
        let voice = VoiceService(folder: models.folder, defaults: UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!,
                                 models: models, synthesizer: { _ in synthesizer }, output: { FakeOutput() },
                                 hearer: { _ in FakeHearer() }, input: { microphone }, permission: { permission })
        return (voice, microphone, synthesizer, root)
    }

    @Test func dictationWritesWhatIsSaidAndStopsReadingAloudFirst() async throws {
        let (voice, microphone, _, root) = try await service(ready: true, permission: true)
        defer { try? FileManager.default.removeItem(at: root) }
        voice.toggle(UUID(), text: "A long reply. Being read.")
        #expect(voice.speaking != nil)
        var text = ""
        voice.toggleDictation { text = $0 }
        try await waitFor(voice.dictating, "listening")
        #expect(voice.speaking == nil)
        microphone.say(2)
        try await waitFor(text == "word word", "heard")
        voice.toggleDictation { text = $0 }
        try await waitFor(!voice.dictating && voice.listener == nil, "stopped")
        #expect(text == "word word")
    }

    // As the mic button writes: after what the message box held as each press came. Stopped, the
    // words were written again, after themselves.
    @Test func dictationStoppedWritesItsWordsOnce() async throws {
        let (voice, microphone, _, root) = try await service(ready: true, permission: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var draft = "Note:"
        func press() {
            let kept = draft
            voice.toggleDictation { heard in draft = heard.isEmpty ? kept : kept + " " + heard }
        }
        press()
        try await waitFor(voice.dictating, "listening")
        microphone.say(2)
        try await waitFor(draft == "Note: word word", "heard")
        press()
        try await waitFor(!voice.dictating && voice.listener == nil, "stopped")
        #expect(draft == "Note: word word")
        // The window closed with the microphone on turns it off.
        press()
        try await waitFor(voice.dictating, "listening")
        voice.leftChat()
        try await waitFor(!voice.dictating && voice.listener == nil, "stopped")
    }

    @Test func theHearingIsOfferedFirstAndARefusedMicrophoneIsSaid() async throws {
        let (voice, _, _, root) = try await service(ready: false, permission: false)
        defer { try? FileManager.default.removeItem(at: root) }
        voice.toggleDictation { _ in }
        #expect(voice.offered == .englishHear)
        voice.acceptOffer()
        try await waitFor(voice.dictationProblem != nil, "the microphone refused")
        #expect(voice.dictationProblem == VoiceService.microphoneRefused)
        #expect(!voice.dictating)
    }
}

// MARK: - Talk

/// Speech wherever samples are loud.
struct FakeDetector: SpeechDetector {
    func probability(of chunk: [Float]) async throws -> Float {
        chunk.contains { abs($0) > 0.05 } ? 0.9 : 0.05
    }
    func reset() async {}
}

/// Talk's shared engine, silent: the test speaks into it.
@MainActor
final class FakeTalkAudio: TalkSound {
    var echoCancelled = true
    var rerouted: (((any Error)?) -> Void)?
    private(set) var samples: HeardSamples?
    private(set) var ended = false
    var queued = 0
    var heard: () -> Void = {}
    func start(into samples: HeardSamples) throws { self.samples = samples }
    func stop() { ended = true }
    func play(_ samples: [Float]) throws { queued += 1 }
    func stopPlayback() { queued = 0 }
    func say(_ seconds: Double, silent: Bool = false) {
        samples?.append([Float](repeating: silent ? 0 : 0.2, count: Int(seconds * 16_000)))
    }
}

@MainActor
final class TalkWorld {
    var sent: [String] = []
    var replying = false
    var speaking = false
    var asking: String?
    var said: [String] = []
    var stops = 0
    var interrupts = true
    var refuses = false

    var hooks: Talk.Hooks {
        Talk.Hooks(send: { [self] in if refuses { return false }; sent.append($0); return true },
                   replying: { [self] in replying }, speaking: { [self] in speaking },
                   stopSpeaking: { [self] in stops += 1; speaking = false },
                   asking: { [self] in asking }, say: { [self] in said.append($0) },
                   interrupts: { [self] in interrupts }, problem: { _ in })
    }
}

@MainActor
struct TalkTests {
    func talk(_ world: TalkWorld) throws -> (Talk, FakeTalkAudio) {
        let audio = FakeTalkAudio()
        let talk = Talk(detector: FakeDetector(), hearer: FakeHearer(), input: audio, hooks: world.hooks, notice: "I need your OK on screen.",
                        tick: .milliseconds(5))
        try talk.start()
        return (talk, audio)
    }

    @Test func aTurnEndsAtAPauseAndIsSent() async throws {
        let world = TalkWorld()
        let (talk, audio) = try talk(world)
        defer { talk.end() }
        // A short sound isn't a turn.
        audio.say(0.2)
        audio.say(1, silent: true)
        audio.say(2)
        audio.say(1, silent: true)
        try await waitFor(world.sent == ["word word"], "the turn sent")
        #expect(talk.lastHeard == "word word")
        world.replying = true
        try await waitFor(talk.phase == .waiting, "waiting")
        world.speaking = true
        try await waitFor(talk.phase == .speaking, "speaking")
    }

    @Test func speakingOverBabyBlueStopsItsVoiceAndWaitsForTheReplyToEnd() async throws {
        let world = TalkWorld()
        world.replying = true
        world.speaking = true
        let (talk, audio) = try talk(world)
        defer { talk.end() }
        audio.say(2)
        try await waitFor(world.stops == 1, "the voice stopped")
        audio.say(1, silent: true)
        try await waitFor(talk.phase == .queued, "waiting for the reply to end")
        #expect(world.sent.isEmpty)
        world.replying = false
        try await waitFor(world.sent == ["word word"], "sent once the reply ended")
    }

    @Test func whileACardAsksNothingIsHeardAndBabyBlueSaysSoOnce() async throws {
        let world = TalkWorld()
        world.asking = "card"
        let (talk, audio) = try talk(world)
        defer { talk.end() }
        audio.say(2)
        audio.say(1, silent: true)
        try await waitFor(talk.phase == .held, "held")
        try await Task.sleep(for: .milliseconds(100))
        #expect(world.sent.isEmpty && world.said == ["I need your OK on screen."])
        world.asking = nil
        audio.say(1)
        audio.say(1, silent: true)
        try await waitFor(world.sent == ["word"], "heard again after the click")
    }

    @Test func withInterruptingOffTheMicrophoneWaitsWhileBabyBlueSpeaks() async throws {
        let world = TalkWorld()
        world.interrupts = false
        world.speaking = true
        let (talk, audio) = try talk(world)
        defer { talk.end() }
        audio.say(2)
        audio.say(1, silent: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(world.stops == 0 && world.sent.isEmpty)
    }

    @Test func endStopsTheMicrophoneAndTheVoice() async throws {
        let world = TalkWorld()
        let (talk, audio) = try talk(world)
        talk.end()
        #expect(audio.ended && !talk.active && world.stops == 1)
    }
}

@MainActor
struct TalkServiceTests {
    @Test func talkNeedsItsPacksThenRunsAndEnds() async throws {
        let root = VoiceModelsTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = try VoiceModelsTests.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        let pack = fake.packs["english-speak"]!
        let models = VoiceModels(folder: root.appending(path: "Voice"),
                                 manifest: VoiceManifest(version: 1, packs: ["english-speak": pack, "english-hear": pack, "talk": pack]))
        try await models.download(.englishSpeak)
        try await models.download(.englishHear)
        let audio = FakeTalkAudio()
        let voice = VoiceService(folder: models.folder, defaults: UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!,
                                 models: models, synthesizer: { _ in FakeSynthesizer() }, output: { FakeOutput() },
                                 hearer: { _ in FakeHearer() }, permission: { true }, detector: { _ in FakeDetector() },
                                 talkAudio: { audio })
        var sent: [String] = []
        let app = VoiceService.TalkApp(send: { sent.append($0); return true }, replying: { false }, asking: { nil })
        voice.toggleTalk(app)
        // Silero's pack first.
        #expect(voice.offered == .talk)
        voice.acceptOffer()
        try await waitFor(voice.talking, "talking")
        audio.say(1)
        audio.say(1, silent: true)
        try await waitFor(sent == ["word"], "sent")
        // In Talk, a reply is read aloud even with Read Replies Aloud off.
        let reply = UUID()
        voice.replyStarted(reply)
        #expect(voice.speaking == reply)
        voice.toggleTalk(app)
        #expect(!voice.talking && audio.ended && voice.speaking == nil)
    }
}

extension TalkServiceTests {
    /// A voice service with every pack here, in a conversation on `audio`.
    static func talking(on audio: FakeTalkAudio, root: URL) async throws -> VoiceService {
        let fake = try VoiceModelsTests.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        let pack = fake.packs["english-speak"]!
        let models = VoiceModels(folder: root.appending(path: "Voice"),
                                 manifest: VoiceManifest(version: 1, packs: ["english-speak": pack, "english-hear": pack, "talk": pack]))
        for each in [VoicePack.englishSpeak, .englishHear, .talk] { try await models.download(each) }
        let voice = VoiceService(folder: models.folder, defaults: UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!,
                                 models: models, synthesizer: { _ in FakeSynthesizer() }, output: { FakeOutput() },
                                 hearer: { _ in FakeHearer() }, permission: { true }, detector: { _ in FakeDetector() },
                                 talkAudio: { audio })
        voice.toggleTalk(VoiceService.TalkApp(send: { _ in true }, replying: { false }, asking: { nil }))
        try await waitFor(voice.talking, "talking")
        return voice
    }

    // Esc does what the bar says: Baby Blue's voice stops and the conversation goes on; with nothing read, it ends.
    @Test func escStopsTheVoiceFirstAndThenEndsTheConversation() async throws {
        let root = VoiceModelsTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = FakeTalkAudio()
        let voice = try await Self.talking(on: audio, root: root)
        voice.replyStarted(UUID())
        #expect(voice.speaking != nil)
        #expect(voice.escape())
        #expect(voice.speaking == nil && voice.talking && !audio.ended)
        #expect(voice.escape())
        #expect(!voice.talking && audio.ended)
        // With nothing read and no conversation, the key is not Baby Blue's.
        #expect(!voice.escape())
    }

    // Headphones plugged in mid-conversation: Talk goes on with what its sound found, or ends saying why.
    @Test func aChangeOfDevicesGoesOnOrEndsSayingWhy() async throws {
        let root = VoiceModelsTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = FakeTalkAudio()
        let voice = try await Self.talking(on: audio, root: root)
        #expect(voice.talkEchoCancelled)
        audio.echoCancelled = false
        audio.rerouted?(nil)
        #expect(voice.talking && !voice.talkEchoCancelled && voice.dictationProblem == nil)
        audio.rerouted?(Microphone.Failure(errorDescription: "Baby Blue can't find a microphone."))
        #expect(!voice.talking && audio.ended)
        #expect(voice.dictationProblem?.contains("can't find a microphone") == true)
    }

    @Test func aDownloadStoppedOnPurposeIsNoFailure() {
        #expect(VoiceModels.isCancellation(CancellationError()))
        #expect(VoiceModels.isCancellation(URLError(.cancelled)))
        #expect(VoiceModels.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        #expect(!VoiceModels.isCancellation(URLError(.notConnectedToInternet)))
    }

    // What is said in Talk goes as its own message: a draft typed before stays in the message box.
    @Test func whatIsSaidLeavesATypedDraftAlone() async throws {
        let fake = try FakeRuntime("babyblue-talk-draft", launcher: "chat_server")
        defer { try? FileManager.default.removeItem(at: fake.root) }
        let state = fake.state()
        defer { state.quit() }
        await state.launch()
        // No model runs yet: nothing goes, and the draft is as it was.
        state.draft.text = "half a thought"
        #expect(!state.sendSpoken("Hello there"))
        #expect(state.draft.text == "half a thought")
        state.server.start("example/Model", settings: ServeSettings(values: ["--port": String(fake.port)]))
        try await waitFor(state.server.phase == .ready, "ready")
        state.section = .chat
        #expect(state.sendSpoken("Hello there"))
        #expect(state.draft.text == "half a thought")
        try await waitFor(state.chats.streaming == nil && state.chats.current?.messages.count == 2, "the reply ends", seconds: 30)
        #expect(state.chats.current?.messages.first?.text == "Hello there")
        #expect(state.draft.text == "half a thought")
    }
}

extension LiveVoiceTests {
    /// Silero from the Talk pack, offline: Kokoro's speech is speech, silence isn't.
    @Test(.enabled(if: environment["BABY_BLUE_LIVE_VOICE"] != nil))
    func sileroTellsSpeechFromSilence() async throws {
        let models = VoiceModels(folder: URL(filePath: Self.environment["BABY_BLUE_LIVE_VOICE"]!, directoryHint: .isDirectory))
        try await models.download(.talk)
        try await models.download(.englishSpeak)
        var speech: [Float] = []
        for try await piece in KokoroSynthesizer(directory: models.directory(.englishSpeak)).audio(for: "Hello! This is Baby Blue, talking with you on your Mac.", voice: "af_heart", speed: 1) {
            speech += piece
        }
        let resampled = stride(from: 0.0, to: Double(speech.count - 1), by: 1.5).map { speech[Int($0)] }
        let detector = SileroDetector(directory: models.directory(.talk))
        var speaking: [Float] = [], silent: [Float] = []
        for start in stride(from: 0, to: resampled.count - Talk.chunk, by: Talk.chunk) {
            speaking.append(try await detector.probability(of: Array(resampled[start..<(start + Talk.chunk)])))
        }
        await detector.reset()
        for _ in 0..<6 { silent.append(try await detector.probability(of: [Float](repeating: 0, count: Talk.chunk))) }
        print("LIVE Silero speech:", speaking.map { String(format: "%.2f", $0) }, "silence:", silent.map { String(format: "%.2f", $0) })
        #expect(speaking.filter { $0 >= Talk.speechThreshold }.count >= speaking.count / 2)
        #expect(silent.allSatisfy { $0 < Talk.silenceThreshold })
    }
}

// MARK: - Audio callbacks, called as AVAudioEngine calls them

import AVFoundation

/// AVAudioEngine calls taps and completion handlers on its own queues. Made on the main actor,
/// Swift 6 traps them there at run time: 0.8.9's microphone crashed so. These call them as the
/// engine does, off the main thread.
@MainActor
struct AudioCallbackTests {
    @Test func theMicrophoneTapTakesTheEnginesAudioOffTheMainThread() async throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let samples = HeardSamples()
        let tap = try AudioCallbacks.tap(format, into: samples)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
        buffer.frameLength = 4800
        for channel in 0..<2 {
            for index in 0..<4800 { buffer.floatChannelData![channel][index] = sin(Float(index) * 0.05) * 0.3 }
        }
        let time = AVAudioTime(sampleTime: 0, atRate: 48_000)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInteractive).async {
                // Twice, as the engine calls it again and again: the converter keeps its state.
                tap(buffer, time)
                tap(buffer, time)
                done.resume()
            }
        }
        let (taken, level) = samples.take()
        // 0.1 s at 48 kHz, twice, is 3,200 samples at 16 kHz, mono, less the resampler's delay.
        #expect(taken.count > 2_900 && taken.count <= 3_200)
        #expect(level > 0.05)
    }

    @Test func aPlayersCompletionRunsOnTheMainActorWhenTheEngineCallsIt() async throws {
        var ran = false
        let handler = AudioCallbacks.played { ran = MainActor.assumeIsolated { true } }
        DispatchQueue.global().async { handler(.dataPlayedBack) }
        try await waitFor(ran, "run on the main actor")
    }

    /// The real player, silent samples, so nothing is heard: each piece played says so.
    @Test func theSpeechPlayerSaysEachPieceWasPlayed() async throws {
        let player = SpeechPlayer(sampleRate: 24_000)
        var heard = 0
        player.heard = { heard += 1 }
        do {
            try player.play([Float](repeating: 0, count: 2_400))
            try player.play([Float](repeating: 0, count: 2_400))
        } catch {
            // No audio output on this machine: nothing to check.
            return
        }
        try await waitFor(heard == 2, "both pieces played", seconds: 5)
        #expect(player.queued == 0)
        player.stopPlayback()
    }
}

@MainActor
struct TalkFallbackTests {
    /// Without echo cancellation, speech while Baby Blue speaks is its own voice: never an interruption,
    /// and the bar says Baby Blue listens while it's quiet.
    @Test func withoutEchoCancellationBabyBlueDoesNotInterruptItself() async throws {
        let root = VoiceModelsTests.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let fake = try VoiceModelsTests.manifest(["kokoro/g2p_vocab.json": Data("{}".utf8)], source: root.appending(path: "source"))
        let pack = fake.packs["english-speak"]!
        let models = VoiceModels(folder: root.appending(path: "Voice"),
                                 manifest: VoiceManifest(version: 1, packs: ["english-speak": pack, "english-hear": pack, "talk": pack]))
        for each in [VoicePack.englishSpeak, .englishHear, .talk] { try await models.download(each) }
        let audio = FakeTalkAudio()
        audio.echoCancelled = false
        let voice = VoiceService(folder: models.folder, defaults: UserDefaults(suiteName: "babyblue-voice-\(UUID().uuidString)")!,
                                 models: models, synthesizer: { _ in FakeSynthesizer() }, output: { FakeOutput() },
                                 hearer: { _ in FakeHearer() }, permission: { true }, detector: { _ in FakeDetector() },
                                 talkAudio: { audio })
        var sent: [String] = []
        voice.toggleTalk(VoiceService.TalkApp(send: { sent.append($0); return true }, replying: { true }, asking: { nil }))
        try await waitFor(voice.talking, "talking")
        #expect(!voice.talkEchoCancelled)
        // Baby Blue speaks; what the microphone hears meanwhile is ignored.
        voice.replyStarted(UUID())
        voice.replyText(voice.speaking!, "A long answer being read. ")
        audio.say(2)
        audio.say(1, silent: true)
        try await Task.sleep(for: .milliseconds(400))
        #expect(voice.speaking != nil && sent.isEmpty)
        voice.endTalk()
    }
}

// MARK: - Settings › Voice, pictured (with SPLASH_APP_SNAPSHOTS)

@MainActor
struct VoiceSettingsPictureTests {
    @Test func settingsShowEachVoiceToHearAndChoose() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "splash-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // The voices as downloaded: their pack's marker, for this manifest.
        let voices = folder.appending(path: "Voice")
        let digest = try #require(VoiceModels(folder: voices).manifest.packs["english-speak"]).digest
        try FileManager.default.createDirectory(at: voices.appending(path: "english-speak"), withIntermediateDirectories: true)
        try digest.write(to: voices.appending(path: "english-speak/.complete"), atomically: true, encoding: .utf8)
        // The app keeps Voice beside the chats' folder.
        let state = AppState.forTests(in: folder.appending(path: "Chats"))
        #expect(state.voice.models.state(.englishSpeak) == .ready)
        state.voice.voice = "bf_emma"
        await Snapshot.save("voice-settings", size: CGSize(width: 600, height: 1000), VoiceSettings().environment(state))
    }
}

// MARK: - How soon reading starts (live, with BABY_BLUE_LIVE_VOICE holding the voices)

extension LiveVoiceTests {
    @Test(.enabled(if: environment["BABY_BLUE_LIVE_VOICE"] != nil))
    func howSoonKokoroSpeaks() async throws {
        let models = VoiceModels(folder: URL(filePath: Self.environment["BABY_BLUE_LIVE_VOICE"]!, directoryHint: .isDirectory))
        try await models.download(.englishSpeak)
        let kokoro = KokoroSynthesizer(directory: models.directory(.englishSpeak))
        func firstAudio(_ sentence: String, voice: String = "af_heart") async throws -> (Duration, Duration, Int) {
            let start = ContinuousClock.now
            var first: Duration?
            var pieces = 0
            for try await _ in kokoro.audio(for: sentence, voice: voice, speed: 1) {
                pieces += 1
                if first == nil { first = ContinuousClock.now - start }
            }
            return (first ?? .zero, ContinuousClock.now - start, pieces)
        }
        let short = "Yep, I'm right here, loud and clear."
        let long = "I'm an AI assistant, specifically the model Qwen4 35B A3B Uncensored from OpenUncensored, served by Splash, and I run privately right here on your Mac, inside the Baby Blue app, so your conversations stay local."
        print("LIVE cold, short: \(try await firstAudio(short))")
        print("LIVE warm, short: \(try await firstAudio(short))")
        print("LIVE warm, long: \(try await firstAudio(long))")
        print("LIVE warm, another voice: \(try await firstAudio(short, voice: "bf_emma"))")
        // The long sentence as Baby Blue reads it now: in pieces, the first heard once it is ready,
        // each next one synthesized while the one before it plays.
        for piece in SpeechText.pieces(of: long) {
            let (_, took, _) = try await firstAudio(piece)
            var samples = 0
            for try await audio in kokoro.audio(for: piece, voice: "af_heart", speed: 1) { samples += audio.count }
            print("LIVE piece \"\(piece)\": synthesized in \(took), plays \(Double(samples) / 24_000) s")
        }
        await kokoro.unload()
        func silence(_ text: String) async throws -> String {
            var samples: [Float] = []
            for try await audio in kokoro.audio(for: text, voice: "af_heart", speed: 1) { samples += audio }
            let loud = samples.indices.filter { abs(samples[$0]) > 0.01 }
            let lead = Double(loud.first ?? 0) / 24_000, tail = Double(samples.count - 1 - (loud.last ?? 0)) / 24_000
            let kept = Speaker.trimmed(samples, rate: 24_000, from: true, pause: Speaker.pause(after: text)).count
            return String(format: "%.2f s, %.2f s silent before, %.2f s after; played %.2f s", Double(samples.count) / 24_000, lead, tail, Double(kept) / 24_000)
        }
        print("LIVE whole long sentence: \(try await silence(long))")
        for piece in SpeechText.pieces(of: long) { print("LIVE \"\(piece)\": \(try await silence(piece))") }
        print("LIVE after unloading, short: \(try await firstAudio(short))")
        await kokoro.unload()
    }
}

// MARK: - The rename from Lagoon

struct RenamedTests {
    @Test func lagoonsFolderBecomesBabyBluesButNothingIsOverwritten() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "babyblue-renamed-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        try manager.createDirectory(at: root.appending(path: "Lagoon/Chats"), withIntermediateDirectories: true)
        try Data("a chat".utf8).write(to: root.appending(path: "Lagoon/Chats/one.json"))
        #expect(Renamed.move(manager, root, from: "Lagoon", to: "Baby Blue"))
        #expect(try String(contentsOf: root.appending(path: "Baby Blue/Chats/one.json"), encoding: .utf8) == "a chat")
        #expect(!manager.fileExists(atPath: root.appending(path: "Lagoon").path))
        // Both there: the new one kept, the old one left alone.
        try manager.createDirectory(at: root.appending(path: "Lagoon"), withIntermediateDirectories: true)
        #expect(!Renamed.move(manager, root, from: "Lagoon", to: "Baby Blue"))
        #expect(manager.fileExists(atPath: root.appending(path: "Lagoon").path))
        #expect(manager.fileExists(atPath: root.appending(path: "Baby Blue/Chats/one.json").path))
        // Neither: nothing.
        #expect(!Renamed.move(manager, root, from: "Nothing", to: "Baby Blue"))
    }

    @Test func anUpdateLeftInLagoonsBundleIsRenamedAndNoOtherIs() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "babyblue-bundle-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        for name in ["Lagoon.app", "Other.app"] {
            try manager.createDirectory(at: root.appending(path: "\(name)/Contents"), withIntermediateDirectories: true)
        }
        Renamed.renameBundle(manager, root.appending(path: "Other.app"))
        #expect(manager.fileExists(atPath: root.appending(path: "Other.app").path))
        Renamed.renameBundle(manager, root.appending(path: "Lagoon.app"))
        #expect(manager.fileExists(atPath: root.appending(path: "Baby Blue.app/Contents").path))
        #expect(!manager.fileExists(atPath: root.appending(path: "Lagoon.app").path))
    }

    @Test func keychainItemsMoveToTheNewServiceWithoutReplacingOnesThere() throws {
        let from = "babyblue-test-old-\(UUID().uuidString)", to = "babyblue-test-new-\(UUID().uuidString)"
        defer {
            for service in [from, to] { for account in ["API key", "search", "kept"] { try? Keychain(service: service, account: account).write(nil) } }
        }
        try Keychain(service: from, account: "API key").write("old key")
        try Keychain(service: from, account: "search").write("tvly-1")
        try Keychain(service: from, account: "kept").write("older")
        try Keychain(service: to, account: "kept").write("newer")
        Renamed.moveKeychain(from: from, to: to)
        #expect(try Keychain(service: to, account: "API key").read() == "old key")
        #expect(try Keychain(service: to, account: "search").read() == "tvly-1")
        #expect(try Keychain(service: to, account: "kept").read() == "newer")
        for account in ["API key", "search", "kept"] { #expect(try Keychain(service: from, account: account).read() == nil) }
    }
}
