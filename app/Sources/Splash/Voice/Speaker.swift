// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import Observation

/// What turns a sentence into audio: Kokoro, or a fake in tests.
protocol SpeechSynthesizer: Sendable {
    /// The audio's samples a second.
    var sampleRate: Double { get }
    /// Its pieces of `sentence`, mono float samples, as each is ready.
    func audio(for sentence: String, voice: String, speed: Float) -> AsyncThrowingStream<[Float], any Error>
    /// Loads what it needs to read in `voice`, ahead of the first sentence.
    func prepare(voice: String) async throws
    /// Frees what it holds in memory; the next sentence loads it again.
    func unload() async
}

/// Kokoro through FluidAudio, from the English pack's folder, with FluidAudio's own downloads off:
/// everything it loads was downloaded and checked by `VoiceModels`.
actor KokoroSynthesizer: SpeechSynthesizer {
    nonisolated let sampleRate: Double = 24_000
    private let directory: URL
    private var manager: KokoroAneManager?

    init(directory: URL) {
        self.directory = directory
    }

    nonisolated func audio(for sentence: String, voice: String, speed: Float) -> AsyncThrowingStream<[Float], any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let manager = try await self.loaded(voice: voice)
                    for try await piece in manager.synthesizeStreaming(text: sentence, voice: voice, speed: speed) {
                        continuation.yield(piece.samples)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func prepare(voice: String) async throws {
        _ = try await loaded(voice: voice)
    }

    private func loaded(voice: String) async throws -> KokoroAneManager {
        if let manager { return manager }
        ModelHub.offlineMode = true
        let manager = KokoroAneManager(variant: .english, defaultVoice: voice, directory: directory)
        try await manager.initialize()
        self.manager = manager
        return manager
    }

    func unload() async {
        await manager?.cleanup()
        manager = nil
    }
}

/// Where speech is heard: the Mac's audio output, or a fake in tests, which must make no sound.
@MainActor
protocol AudioOutput: AnyObject {
    /// Pieces handed over and not yet heard.
    var queued: Int { get }
    /// Told each time a piece has been heard.
    var heard: () -> Void { get set }
    func play(_ samples: [Float]) throws
    /// Stops what is heard at once and forgets what was queued.
    func stopPlayback()
}

/// Plays audio as it is handed over, one piece after another, and says when each has been heard.
@MainActor
final class SpeechPlayer: AudioOutput {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    /// Pieces handed over and not yet heard.
    private(set) var queued = 0
    /// Told each time a piece has been heard.
    var heard: () -> Void = {}
    private var generation = 0

    init(sampleRate: Double) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    /// Plays `samples` once what is queued has played.
    func play(_ samples: [Float]) throws {
        guard !samples.isEmpty, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
        }
        if !engine.isRunning { try engine.start() }
        queued += 1
        let generation = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: AudioCallbacks.played { [weak self] in
            guard let self, self.generation == generation else { return }
            self.queued -= 1
            self.heard()
        })
        if !node.isPlaying { node.play() }
    }

    /// Stops at once and forgets what was queued.
    func stopPlayback() {
        generation += 1
        node.stop()
        queued = 0
        // Stopped, not paused: the output is let go, as Talk's voice-processing engine wants it.
        engine.stop()
    }
}

/// Reads sentences aloud, one message at a time: each is synthesized while the one before it
/// plays, keeping at most two ahead of what is heard, and synthesis waits while `held` (as while
/// the model's server reads a prompt, on the same Neural Engine). Pushed sentences of the message
/// under way are read in turn; `finish` says no more will come.
@MainActor @Observable
final class Speaker {
    /// The message being read, until its last sentence has been heard or reading stops.
    private(set) var speaking: UUID? {
        didSet { if speaking != oldValue { onSpeaking(speaking) } }
    }
    /// Told whenever `speaking` changes.
    @ObservationIgnored var onSpeaking: (UUID?) -> Void = { _ in }
    /// Whether the reading under way is heard yet: until then it is prepared, the model loading or
    /// the first piece synthesized.
    private(set) var sounding = false {
        didSet { if sounding != oldValue { onSounding() } }
    }
    /// Told whenever `sounding` changes.
    @ObservationIgnored var onSounding: () -> Void = {}
    /// The voice of the reading under way, where it has one of its own, as a sample.
    @ObservationIgnored private var readingVoice: String?
    /// Why the last reading failed, if it did.
    private(set) var failure: String?
    /// Whether synthesis waits.
    var held = false {
        didSet { if !held { wake() } }
    }

    @ObservationIgnored private let synthesizer: any SpeechSynthesizer
    @ObservationIgnored private var player: any AudioOutput
    @ObservationIgnored private let standardOutput: any AudioOutput
    @ObservationIgnored private var sentences: [String] = []
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var waiting: CheckedContinuation<Void, Never>?
    /// Each reading's own number, so that one stopped never goes on as the next.
    @ObservationIgnored private var run = 0
    @ObservationIgnored var voice: String
    @ObservationIgnored var speed: Float
    /// At most this many sentences are synthesized ahead of what is heard.
    static let ahead = 2

    init(synthesizer: any SpeechSynthesizer, voice: String, speed: Float, output: (any AudioOutput)? = nil) {
        self.synthesizer = synthesizer
        self.voice = voice
        self.speed = speed
        let output = output ?? SpeechPlayer(sampleRate: synthesizer.sampleRate)
        player = output
        standardOutput = output
        output.heard = { [weak self] in self?.wake() }
    }

    /// Speaks through `output` from now on, as Talk's shared engine; nil for the usual one.
    func use(_ output: (any AudioOutput)?) {
        stop()
        player = output ?? standardOutput
        player.heard = { [weak self] in self?.wake() }
    }

    /// Starts reading `message`, in place of anything being read, in `voice` if given, else the
    /// speaker's; its sentences come with `push`.
    func start(_ message: UUID, voice: String? = nil) {
        stop()
        readingVoice = voice
        speaking = message
        failure = nil
        let run = run
        reader = Task { [weak self] in await self?.read(run) }
    }

    /// The next sentences of the message being read.
    func push(_ more: [String]) {
        guard speaking != nil, !more.isEmpty else { return }
        sentences += more.flatMap(SpeechText.pieces(of:))
        wake()
    }

    /// No more sentences will come for the message being read.
    func finish() {
        finished = true
        wake()
    }

    /// Reads all of `text` as `message`, in `voice` if given.
    func speak(_ text: String, as message: UUID, voice: String? = nil) {
        start(message, voice: voice)
        push(SpeechText.sentences(of: text))
        finish()
    }

    /// Stops reading at once.
    func stop() {
        run += 1
        reader?.cancel()
        reader = nil
        sentences = []
        finished = false
        player.stopPlayback()
        speaking = nil
        sounding = false
        wake()
    }

    /// Loads the voice now, so the next reading starts at once.
    func warm() {
        let (synthesizer, voice) = (synthesizer, voice)
        Task { try? await synthesizer.prepare(voice: voice) }
    }

    func unload() async {
        await synthesizer.unload()
    }

    private func wake() {
        waiting?.resume()
        waiting = nil
    }

    private func pause() async {
        await withCheckedContinuation { waiting = $0 }
    }

    /// What is heard: louder than this.
    static let quiet: Float = 0.005

    /// The pause after `piece`, in seconds: short after a comma, longer after a sentence.
    static func pause(after piece: String) -> Double {
        guard let last = piece.trimmingCharacters(in: .whitespaces).last else { return 0.2 }
        if ".!?…".contains(last) { return 0.35 }
        if ",;:—–-".contains(last) { return 0.12 }
        return 0.2
    }

    /// `samples` with the silence Kokoro leaves before a sentence (about 0.3 s) cut to 0.04 s
    /// where `from`, and the silence after it (about 0.5 s) cut to `pause` where given. Audio
    /// heard nowhere is left as it is.
    static func trimmed(_ samples: [Float], rate: Double, from: Bool, pause: Double?) -> [Float] {
        guard let firstHeard = samples.firstIndex(where: { abs($0) > quiet }),
              let lastHeard = samples.lastIndex(where: { abs($0) > quiet })
        else { return samples }
        let start = from ? max(0, firstHeard - Int(0.04 * rate)) : 0
        let end = pause.map { min(samples.count, lastHeard + 1 + Int($0 * rate)) } ?? samples.count
        return Array(samples[start..<end])
    }

    private func read(_ run: Int) async {
        while !Task.isCancelled, self.run == run {
            if held || player.queued >= Self.ahead || (sentences.isEmpty && !finished) {
                await pause()
                continue
            }
            guard !sentences.isEmpty else {
                // Every sentence synthesized: done once the last has been heard.
                if player.queued == 0 { break }
                await pause()
                continue
            }
            let sentence = sentences.removeFirst()
            do {
                // Each piece played once the next comes, the last once the sentence is done: the
                // silence Kokoro leaves around a sentence trimmed to the pause it ends with.
                var waiting: [Float]?
                var first = true
                for try await samples in synthesizer.audio(for: sentence, voice: readingVoice ?? voice, speed: speed) {
                    guard !Task.isCancelled, self.run == run else { return }
                    if let waiting {
                        try player.play(Self.trimmed(waiting, rate: synthesizer.sampleRate, from: first, pause: nil))
                        first = false
                        sounding = true
                    }
                    waiting = samples
                }
                guard !Task.isCancelled, self.run == run else { return }
                if let waiting {
                    try player.play(Self.trimmed(waiting, rate: synthesizer.sampleRate, from: first, pause: Self.pause(after: sentence)))
                    sounding = true
                }
            } catch {
                if Task.isCancelled { return }
                failure = error.localizedDescription
                break
            }
        }
        if self.run == run, !Task.isCancelled {
            speaking = nil
            sounding = false
            finished = false
        }
    }
}
