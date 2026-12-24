// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
@preconcurrency import AVFoundation
import Foundation
import Observation

/// What the microphone heard, 16 kHz mono, handed over from the audio thread, and how loud it was.
final class HeardSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var loudness: Float = 0

    func append(_ more: [Float]) {
        let power = more.isEmpty ? 0 : (more.reduce(0) { $0 + $1 * $1 } / Float(more.count)).squareRoot()
        lock.withLock {
            samples += more
            loudness = max(power, loudness * 0.8)
        }
    }

    /// What came since the last take, and the loudness lately.
    func take() -> (samples: [Float], level: Float) {
        lock.withLock {
            defer { samples.removeAll(keepingCapacity: true) }
            return (samples, loudness)
        }
    }
}

/// The callbacks AVAudioEngine calls on its own queues, made here, off the main actor: a closure
/// made in a main-actor method belongs to the main actor, and Swift 6 checks at run time that it
/// runs there, stopping the app when the audio queue calls it (0.8.9's microphone crashed so).
enum AudioCallbacks {
    /// The tap that turns what an input delivers in `format` into 16 kHz mono for `samples`.
    nonisolated static func tap(_ format: AVAudioFormat, into samples: HeardSamples) throws -> AVAudioNodeTapBlock {
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Listener.sampleRate, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: format, to: target) else {
            throw Microphone.Failure(errorDescription: "Baby Blue can't read this microphone.")
        }
        return { pcm, _ in
            let capacity = AVAudioFrameCount(Double(pcm.frameLength) * Listener.sampleRate / format.sampleRate) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var given = false
            converter.convert(to: out, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return pcm
            }
            guard let channel = out.floatChannelData?[0] else { return }
            samples.append(Array(UnsafeBufferPointer(start: channel, count: Int(out.frameLength))))
        }
    }

    /// A player's completion handler that runs `body` on the main actor.
    nonisolated static func played(_ body: @escaping @MainActor @Sendable () -> Void) -> AVAudioPlayerNodeCompletionHandler {
        { _ in Task { @MainActor in body() } }
    }
}

/// Where words come from: the microphone, or in tests, samples given.
@MainActor
protocol SoundInput: AnyObject {
    func start(into samples: HeardSamples) throws
    func stop()
}

/// The Mac's microphone through AVAudioEngine, converted to 16 kHz mono on the audio thread.
@MainActor
final class Microphone: SoundInput {
    private let engine = AVAudioEngine()
    private var samples: HeardSamples?
    private var watch: (any NSObjectProtocol)?

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    func start(into samples: HeardSamples) throws {
        try begin(into: samples)
        self.samples = samples
        // Another microphone, or headphones plugged in: the engine stops itself and says so. It
        // starts again on the one there now, so that dictation doesn't go deaf without a word.
        watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.devicesChanged() }
        }
    }

    private func devicesChanged() {
        guard let samples, !engine.isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        do {
            try begin(into: samples)
            VoiceLog.write("Dictation: the microphone changed; listening on the one there now")
        } catch {
            VoiceLog.write("Dictation: the microphone changed and didn't start again: \(VoiceLog.describe(error))")
        }
    }

    private func begin(into samples: HeardSamples) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure(errorDescription: "Baby Blue can't find a microphone.") }
        input.installTap(onBus: 0, bufferSize: 4096, format: format, block: try AudioCallbacks.tap(format, into: samples))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() {
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        samples = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}

/// Dictation: what the microphone hears, as text that grows as the user speaks. About once a
/// second the piece under way is heard again whole, so its words settle as more come; a piece is
/// cut at its quietest moment once it nears 25 seconds (Nava reads at most 30), and stop hears the
/// last piece once more, for the final text.
@MainActor @Observable
final class Listener {
    nonisolated static let sampleRate: Double = 16_000
    /// The longest piece heard at once, in seconds.
    static let longest = 25.0

    private(set) var level: Float = 0
    private(set) var listening = false
    /// The text so far: the pieces finished, and the latest hearing of the one under way.
    private(set) var text = ""
    @ObservationIgnored var onText: (String) -> Void = { _ in }

    @ObservationIgnored private let hearer: any Hearer
    @ObservationIgnored private let input: any SoundInput
    @ObservationIgnored private let samples = HeardSamples()
    @ObservationIgnored private var finished: [String] = []
    @ObservationIgnored private var piece: [Float] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let interval: Duration

    init(hearer: any Hearer, input: (any SoundInput)? = nil, interval: Duration = .seconds(1)) {
        self.hearer = hearer
        self.input = input ?? Microphone()
        self.interval = interval
    }

    func start() throws {
        guard !listening else { return }
        try input.start(into: samples)
        listening = true
        loop = Task { [weak self] in await self?.run() }
    }

    /// Stops listening and returns the final text.
    func stop() async -> String {
        guard listening else { return text }
        listening = false
        input.stop()
        loop?.cancel()
        _ = await loop?.value
        loop = nil
        level = 0
        piece += samples.take().samples
        let last = (try? await hearer.text(of: piece)) ?? ""
        if !last.isEmpty { finished.append(last) }
        piece = []
        publish(finished.joined(separator: " "))
        return text
    }

    private func run() async {
        var heard = ContinuousClock.now
        while !Task.isCancelled, listening {
            try? await Task.sleep(for: .milliseconds(100))
            let (more, loudness) = samples.take()
            piece += more
            level = min(loudness * 8, 1)
            guard ContinuousClock.now - heard >= interval, !more.isEmpty || piece.count > 0 else { continue }
            heard = .now
            if Double(piece.count) >= Self.longest * Self.sampleRate {
                let cut = Self.quietest(in: piece, after: piece.count - Int(5 * Self.sampleRate))
                let done = Array(piece[..<cut])
                piece = Array(piece[cut...])
                if let words = try? await hearer.text(of: done), !words.isEmpty { finished.append(words) }
            }
            guard !Task.isCancelled, listening else { break }
            let guess = (try? await hearer.text(of: piece)) ?? ""
            guard !Task.isCancelled, listening else { break }
            publish((finished + [guess]).filter { !$0.isEmpty }.joined(separator: " "))
        }
    }

    private func publish(_ new: String) {
        guard new != text else { return }
        text = new
        onText(new)
    }

    /// Where `samples` is quietest after `start`, by 0.3-second windows: where a piece is cut.
    static func quietest(in samples: [Float], after start: Int) -> Int {
        let window = Int(0.3 * sampleRate)
        var best = samples.count, quietest = Float.infinity
        var position = max(start, 0)
        while position + window <= samples.count {
            let power = samples[position..<(position + window)].reduce(0) { $0 + $1 * $1 }
            if power < quietest {
                quietest = power
                best = position + window / 2
            }
            position += window / 2
        }
        return best
    }
}
