// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import Observation

/// What tells speech from silence, a 256 ms chunk (4096 samples at 16 kHz) at a time: Silero, or a
/// fake in tests.
protocol SpeechDetector: Sendable {
    /// How likely the chunk is speech, from 0 to 1.
    func probability(of chunk: [Float]) async throws -> Float
    func reset() async
}

/// Silero VAD through FluidAudio, from the Talk pack, with FluidAudio's own downloads off.
actor SileroDetector: SpeechDetector {
    private let directory: URL
    private var manager: VadManager?
    private var state: VadStreamState?

    init(directory: URL) {
        self.directory = directory
    }

    func probability(of chunk: [Float]) async throws -> Float {
        let manager = try await loaded()
        let current: VadStreamState
        if let state { current = state } else { current = await manager.makeStreamState() }
        let result = try await manager.processStreamingChunk(chunk, state: current)
        state = result.state
        return result.probability
    }

    func reset() async {
        state = nil
    }

    private func loaded() async throws -> VadManager {
        if let manager { return manager }
        ModelHub.offlineMode = true
        let manager = try await VadManager(config: .default, modelDirectory: directory)
        self.manager = manager
        return manager
    }
}

/// Talk's sound: what the microphone hears, and Baby Blue's voice, and whether Apple's echo
/// cancellation keeps the one out of the other.
@MainActor
protocol TalkSound: SoundInput, AudioOutput {
    /// Whether Baby Blue's own voice is taken out of what the microphone hears: without it, Talk
    /// listens only while Baby Blue is quiet.
    var echoCancelled: Bool { get }
    /// Told when the Mac's microphone or speakers changed under a conversation: with nil once
    /// Talk's sound runs on the new ones (`echoCancelled` may differ), or with why it couldn't.
    var rerouted: (((any Error)?) -> Void)? { get set }
}

/// What Baby Blue notes of its voice's audio, for a problem to be told from afar:
/// ~/Library/Logs/Baby Blue/voice.log.
enum VoiceLog {
    static func write(_ line: String) {
        let folder = URL.libraryDirectory.appending(path: "Logs/\(Brand.folder)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "voice.log")
        let stamped = "\(Date.now.formatted(.iso8601)) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(stamped.utf8))
        } else {
            try? Data(stamped.utf8).write(to: file)
        }
    }

    /// `error` as the log has it: its domain and code, which tell Core Audio's errors apart.
    static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code): \(error.localizedDescription)"
    }
}

/// One audio engine for Talk, the microphone and Baby Blue's voice on it, with Apple's voice
/// processing on its input: its echo cancellation takes out what the engine itself plays, so
/// Baby Blue doesn't hear itself and can be interrupted by voice. Where voice processing won't start
/// (Core Audio's -10875 on a Mac in December 2026), it tries again with the microphone wired into
/// the graph through a silent mixer, and failing that, runs without it: the microphone on an
/// engine of its own, the voice on the usual player, and Talk listening only while Baby Blue is quiet.
@MainActor
final class TalkAudio: TalkSound {
    private var engine = AVAudioEngine()
    private var node = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private(set) var queued = 0
    var heard: () -> Void = {}
    private var generation = 0
    private(set) var echoCancelled = false
    /// The voice's way out without voice processing.
    private var player: SpeechPlayer?

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Where voice processing failed both ways: this microphone, this macOS and this Baby Blue. Talk
    /// doesn't try it again there, which cost a second or two each time and could leave the
    /// microphone unready, until one of them changes.
    nonisolated static let failedKey = "voice.echoCancellationFailed"
    private let defaults: UserDefaults
    /// The setup a test names; nil for the Mac's own, read each time: the microphone can change.
    private let fixedSetup: String?
    private var setup: String { fixedSetup ?? Self.setup() }
    var rerouted: (((any Error)?) -> Void)?
    /// Where what is heard goes, while Talk runs.
    private var samples: HeardSamples?
    private var watch: (any NSObjectProtocol)?
    private var restarting = false

    init(sampleRate: Double = 24_000, defaults: UserDefaults = .standard, setup: String? = nil) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        self.defaults = defaults
        fixedSetup = setup
    }

    /// The microphone, macOS and Baby Blue Talk runs with now.
    static func setup() -> String {
        let microphone = AVCaptureDevice.default(for: .audio)?.uniqueID ?? "no microphone"
        let info = Bundle.main.infoDictionary ?? [:]
        let app = "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))"
        return "\(microphone); \(ProcessInfo.processInfo.operatingSystemVersionString); Baby Blue \(app)"
    }

    /// Whether echo cancellation is tried: not where it has failed before.
    var triesEchoCancellation: Bool { defaults.string(forKey: Self.failedKey) != setup }

    func start(into samples: HeardSamples) throws {
        try begin(into: samples)
        self.samples = samples
        // Headphones plugged in or taken out, another microphone chosen: the engine stops itself
        // and says so, and Talk would hear nothing more without a word.
        watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            guard let changed = note.object as AnyObject? else { return }
            let id = ObjectIdentifier(changed)
            Task { @MainActor in self?.devicesChanged(under: id) }
        }
    }

    /// Starts Talk's sound again on the Mac's devices as they are now, where `engine` is the one
    /// that stopped for their change. Voice processing coming on says the same of an engine that
    /// goes on running: that is no change of devices.
    private func devicesChanged(under engine: ObjectIdentifier) {
        guard let samples, !restarting, engine == ObjectIdentifier(self.engine), !self.engine.isRunning else { return }
        restarting = true
        defer { restarting = false }
        VoiceLog.write("Talk: the microphone or the speakers changed; starting again on them")
        stopPlayback()
        player = nil
        tearDown()
        do {
            try begin(into: samples)
            rerouted?(nil)
        } catch {
            VoiceLog.write("Talk: didn't start again: \(VoiceLog.describe(error))")
            rerouted?(error)
        }
    }

    private func begin(into samples: HeardSamples) throws {
        if triesEchoCancellation {
            for wired in [true, false] {
                do {
                    try startProcessed(into: samples, wired: wired)
                    echoCancelled = true
                    defaults.removeObject(forKey: Self.failedKey)
                    VoiceLog.write("Talk: echo cancellation on\(wired ? ", microphone wired through a silent mixer" : "")")
                    return
                } catch {
                    VoiceLog.write("Talk: voice processing didn't start (\(wired ? "wired" : "tap only")): \(VoiceLog.describe(error))")
                    tearDown()
                }
            }
            defaults.set(setup, forKey: Self.failedKey)
        } else {
            VoiceLog.write("Talk: echo cancellation failed here before; not tried until the microphone, macOS or Baby Blue changes")
        }
        // Without voice processing: the microphone alone here, the voice on the usual player. Just
        // after voice processing let go, the microphone can be unready a moment (!dev): tried
        // three times.
        for attempt in 1...Self.microphoneTries {
            do {
                try startPlain(into: samples)
                break
            } catch {
                VoiceLog.write("Talk: the microphone didn't start (try \(attempt) of \(Self.microphoneTries)): \(VoiceLog.describe(error))")
                tearDown()
                if attempt == Self.microphoneTries { throw error }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        let player = SpeechPlayer(sampleRate: format.sampleRate)
        // Weakly: the player keeps this closure, and would keep itself.
        player.heard = { [weak self, weak player] in
            guard let self, let player else { return }
            self.queued = player.queued
            self.heard()
        }
        self.player = player
        echoCancelled = false
        VoiceLog.write("Talk: running without echo cancellation; listening while Baby Blue is quiet")
    }

    private func startProcessed(into samples: HeardSamples, wired: Bool) throws {
        let input = engine.inputNode
        _ = engine.outputNode
        try input.setVoiceProcessingEnabled(true)
        // Other apps' sound stays as loud as it was.
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw Failure(errorDescription: "Baby Blue can't find a microphone.") }
        VoiceLog.write("Talk: voice processing input \(inputFormat), output \(engine.outputNode.outputFormat(forBus: 0))")
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        if wired {
            // The microphone in the graph, silent: voice processing renders its input with its output.
            let sink = AVAudioMixerNode()
            engine.attach(sink)
            engine.connect(input, to: sink, format: inputFormat)
            engine.connect(sink, to: engine.mainMixerNode, format: nil)
            sink.outputVolume = 0
        }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: try AudioCallbacks.tap(inputFormat, into: samples))
        engine.prepare()
        try engine.start()
    }

    static let microphoneTries = 3

    private func startPlain(into samples: HeardSamples) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw Failure(errorDescription: "Baby Blue can't find a microphone.") }
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat, block: try AudioCallbacks.tap(inputFormat, into: samples))
        engine.prepare()
        try engine.start()
    }

    /// A fresh engine, the last one's voice processing off and its nodes let go.
    private func tearDown() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        engine = AVAudioEngine()
        node = AVAudioPlayerNode()
    }

    func play(_ samples: [Float]) throws {
        if let player {
            try player.play(samples)
            queued = player.queued
            return
        }
        guard !samples.isEmpty, engine.isRunning,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        queued += 1
        let generation = generation
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack, completionHandler: AudioCallbacks.played { [weak self] in
            guard let self, self.generation == generation else { return }
            self.queued -= 1
            self.heard()
        })
        if !node.isPlaying { node.play() }
    }

    /// Stops what Baby Blue says, at once; the microphone goes on.
    func stopPlayback() {
        if let player {
            player.stopPlayback()
            queued = 0
            return
        }
        generation += 1
        node.stop()
        queued = 0
    }

    /// Ends Talk's engine: the voice and the microphone.
    func stop() {
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        samples = nil
        stopPlayback()
        player = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if echoCancelled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
    }
}

/// A spoken conversation in the open chat: Baby Blue listens, notices when the user has stopped, sends
/// what was said as a message, reads the reply aloud as it streams (`VoiceService`), and listens
/// again.
///
/// - The user's turn starts after about half a second of speech (two chunks Silero finds likely),
///   and ends after about 0.8 s of silence (three chunks it doesn't), or at 25 s.
/// - Speech while Baby Blue speaks stops its voice, never the agent; what is then said is sent once
///   the reply has ended. With interrupting by voice off, the microphone is ignored while Baby Blue
///   speaks.
/// - While a permission card asks, the microphone is ignored, and Baby Blue says once that it needs
///   the user's OK on screen.
@MainActor @Observable
final class Talk {
    enum Phase: Equatable {
        case listening
        /// The user's words being heard into text.
        case hearing
        /// Sent: the agent works.
        case waiting
        case speaking
        /// What the user said waits for the reply to end.
        case queued
        /// A permission card asks.
        case held
    }

    private(set) var phase: Phase = .listening
    private(set) var level: Float = 0
    /// What the user last said, as heard.
    private(set) var lastHeard = ""
    private(set) var active = false

    /// The app's side of it.
    struct Hooks {
        /// Sends `text` as a message; false where it couldn't, as with no model running.
        var send: @MainActor (String) -> Bool
        var replying: @MainActor () -> Bool
        var speaking: @MainActor () -> Bool
        var stopSpeaking: @MainActor () -> Void
        /// The permission card open, if one is.
        var asking: @MainActor () -> String?
        /// Says `text` aloud, as Baby Blue's notice of a card.
        var say: @MainActor (String) -> Void
        /// Whether speech may interrupt Baby Blue's voice.
        var interrupts: @MainActor () -> Bool
        /// Why a message couldn't be sent.
        var problem: @MainActor (String) -> Void
    }

    @ObservationIgnored private let detector: any SpeechDetector
    @ObservationIgnored private let hearer: any Hearer
    @ObservationIgnored private let input: any SoundInput
    @ObservationIgnored private let hooks: Hooks
    @ObservationIgnored private let notice: String
    @ObservationIgnored private let samples = HeardSamples()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pending: [Float] = []
    @ObservationIgnored private var utterance: [Float] = []
    /// The last chunk before speech began, kept so the first syllable isn't lost.
    @ObservationIgnored private var before: [Float] = []
    @ObservationIgnored private var speechChunks = 0
    @ObservationIgnored private var silentChunks = 0
    @ObservationIgnored private var inSpeech = false
    @ObservationIgnored private var hearingNow = false
    @ObservationIgnored private var queuedText: String?
    @ObservationIgnored private var noticedCard: String?
    @ObservationIgnored private let tick: Duration

    static let chunk = 4096
    static let speechThreshold: Float = 0.5
    static let silenceThreshold: Float = 0.35
    /// Chunks of speech that start a turn, and of silence that end one.
    static let startChunks = 2
    static let endChunks = 3
    static let longest = 25.0

    init(detector: any SpeechDetector, hearer: any Hearer, input: any SoundInput, hooks: Hooks, notice: String,
         tick: Duration = .milliseconds(100)) {
        self.detector = detector
        self.hearer = hearer
        self.input = input
        self.hooks = hooks
        self.notice = notice
        self.tick = tick
    }

    func start() throws {
        guard !active else { return }
        try input.start(into: samples)
        active = true
        loop = Task { [weak self] in await self?.run() }
    }

    /// Ends the conversation: the microphone off, and Baby Blue's voice with it.
    func end() {
        guard active else { return }
        active = false
        loop?.cancel()
        loop = nil
        hooks.stopSpeaking()
        input.stop()
        level = 0
    }

    private func run() async {
        while !Task.isCancelled, active {
            try? await Task.sleep(for: tick)
            let (more, loudness) = samples.take()
            level = min(loudness * 8, 1)
            pending += more
            await sendQueued()
            // A card asking: nothing is heard, and Baby Blue says so once.
            if let card = hooks.asking() {
                pending.removeAll()
                resetTurn()
                if noticedCard != card {
                    noticedCard = card
                    hooks.say(notice)
                }
                refresh()
                continue
            }
            let muted = hooks.speaking() && !hooks.interrupts()
            while pending.count >= Self.chunk {
                let chunk = Array(pending.prefix(Self.chunk))
                pending.removeFirst(Self.chunk)
                if muted || hearingNow {
                    resetTurn()
                    continue
                }
                let probability = (try? await detector.probability(of: chunk)) ?? 0
                guard active else { return }
                await take(chunk, probability: probability)
            }
            refresh()
        }
    }

    private func take(_ chunk: [Float], probability: Float) async {
        if inSpeech {
            utterance += chunk
            silentChunks = probability < Self.silenceThreshold ? silentChunks + 1 : 0
            if silentChunks >= Self.endChunks || Double(utterance.count) >= Self.longest * Listener.sampleRate {
                await finishTurn()
            }
        } else if probability >= Self.speechThreshold {
            speechChunks += 1
            utterance += chunk
            if speechChunks >= Self.startChunks {
                inSpeech = true
                utterance = before + utterance
                // Speech while Baby Blue speaks: its voice stops, never the agent.
                if hooks.speaking() { hooks.stopSpeaking() }
            }
        } else {
            speechChunks = 0
            utterance.removeAll()
            before = chunk
        }
    }

    private func finishTurn() async {
        let spoken = utterance
        resetTurn()
        hearingNow = true
        refresh()
        let text = (try? await hearer.text(of: spoken)) ?? ""
        hearingNow = false
        guard active else { return }
        if !text.isEmpty {
            lastHeard = text
            if hooks.replying() {
                queuedText = [queuedText, text].compactMap { $0 }.joined(separator: " ")
            } else if !hooks.send(text) {
                hooks.problem("Baby Blue couldn't send what you said. Is the model running?")
            }
        }
        refresh()
    }

    /// What the user said while the reply streamed goes once it has ended.
    private func sendQueued() async {
        guard let text = queuedText, !hooks.replying() else { return }
        queuedText = nil
        if !hooks.send(text) { hooks.problem("Baby Blue couldn't send what you said. Is the model running?") }
    }

    private func resetTurn() {
        inSpeech = false
        speechChunks = 0
        silentChunks = 0
        utterance.removeAll()
        before.removeAll()
    }

    private func refresh() {
        let next: Phase = if hooks.asking() != nil { .held }
            else if hearingNow { .hearing }
            else if queuedText != nil { .queued }
            else if hooks.speaking() { .speaking }
            else if hooks.replying() { .waiting }
            else { .listening }
        if next != phase { phase = next }
    }
}
