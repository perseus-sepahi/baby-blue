// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import AVFoundation
import AppKit
import Foundation
import Observation

/// Baby Blue's voice as the app uses it: the user's settings, the models (downloaded once, on first
/// use, after asking), and reading aloud: a reply on request, from the speaker button under it,
/// or every reply as it streams when Read Replies Aloud is on. Esc stops reading, and so do
/// another chat, a new message and quitting. Kokoro leaves memory after five idle minutes.
@MainActor @Observable
final class VoiceService {
    /// A voice as Settings lists it.
    struct Voice: Identifiable, Hashable {
        let id: String
        let name: String
        /// Kokoro's own grade of it, A best.
        let grade: String
        /// "American" or "British".
        let accent: String
        let woman: Bool
    }

    /// The best-graded of Kokoro's English voices (VOICES.md), two of each: American and British,
    /// women and men. Kokoro grades its men's voices lower; these are its best.
    static let englishVoices: [Voice] = [
        Voice(id: "af_heart", name: "Heart", grade: "A", accent: "American", woman: true),
        Voice(id: "af_bella", name: "Bella", grade: "A−", accent: "American", woman: true),
        Voice(id: "am_michael", name: "Michael", grade: "C+", accent: "American", woman: false),
        Voice(id: "am_fenrir", name: "Fenrir", grade: "C+", accent: "American", woman: false),
        Voice(id: "bf_emma", name: "Emma", grade: "B−", accent: "British", woman: true),
        Voice(id: "bf_isabella", name: "Isabella", grade: "C", accent: "British", woman: true),
        Voice(id: "bm_george", name: "George", grade: "C", accent: "British", woman: false),
        Voice(id: "bm_fable", name: "Fable", grade: "C", accent: "British", woman: false),
    ]
    nonisolated static let defaultVoice = "af_heart"
    static let speeds: ClosedRange<Double> = 0.8...1.4
    /// What `voice` says when Settings plays it.
    static func sample(_ voice: Voice) -> String {
        "Hi, I'm \(voice.name). I can read Baby Blue's replies aloud, right here on your Mac."
    }
    /// How long Kokoro stays in memory once nothing is read.
    static let idle: Duration = .seconds(300)

    let models: VoiceModels
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let makeSynthesizer: @MainActor (VoiceModels) -> any SpeechSynthesizer
    @ObservationIgnored private let output: (() -> any AudioOutput)?

    var voice: String {
        didSet {
            defaults.set(voice, forKey: Keys.voice)
            speaker?.voice = voice
        }
    }

    var speed: Double {
        didSet {
            defaults.set(speed, forKey: Keys.speed)
            speaker?.speed = Float(speed)
        }
    }

    /// The dictation under way.
    private(set) var listener: Listener?
    var dictating: Bool { listener?.listening == true }
    var dictationLevel: Float { listener?.level ?? 0 }
    /// Why dictation couldn't start, as the microphone refused.
    var dictationProblem: String?
    @ObservationIgnored private var hearer: (any Hearer)?
    @ObservationIgnored private let makeHearer: @MainActor (URL) -> any Hearer
    @ObservationIgnored private let makeInput: (@MainActor () -> any SoundInput)?
    @ObservationIgnored private let permission: @MainActor () async -> Bool

    /// The spoken conversation under way.
    private(set) var talk: Talk?
    var talking: Bool { talk?.active == true }
    /// Whether speaking interrupts Baby Blue's voice in Talk; off, the microphone waits while it speaks.
    var interruptsByVoice: Bool {
        didSet { defaults.set(interruptsByVoice, forKey: Keys.interrupts) }
    }
    @ObservationIgnored private var talkAudio: (any TalkSound)?
    /// Whether Talk takes Baby Blue's voice out of what it hears; without it, it listens only while
    /// Baby Blue is quiet.
    private(set) var talkEchoCancelled = true
    @ObservationIgnored private let makeDetector: @MainActor (URL) -> any SpeechDetector
    @ObservationIgnored private let makeTalkAudio: @MainActor () -> any TalkSound

    /// Every reply read as it streams. Off unless Settings turns it on: a reply is read when its
    /// speaker button is pressed.
    var readAloud: Bool {
        didSet { defaults.set(readAloud, forKey: Keys.readAloud) }
    }

    /// The download Baby Blue asks about, as a sheet, and what it was asked for.
    var offered: VoicePack?
    @ObservationIgnored private var afterDownload: (() -> Void)?

    private(set) var speaker: Speaker?
    /// The message being read.
    var speaking: UUID? { speaker?.speaking }
    /// Whether the message being read is still being prepared, nothing of it heard yet.
    var preparing: Bool { speaker?.speaking != nil && speaker?.sounding == false }
    /// Told whenever the message being read changes, and as it is first heard, for the
    /// transcript to show it (`preparing` says which).
    @ObservationIgnored var speakingChanged: (UUID?) -> Void = { _ in }
    /// The reply read as it streams, and its text so far as sentences.
    @ObservationIgnored private var streaming: (id: UUID, text: SpeechText)?
    @ObservationIgnored private var unloading: Task<Void, Never>?
    @ObservationIgnored private var keys: Any?

    /// Whether the model's server reads a prompt now, on the Neural Engine Kokoro shares: it then
    /// synthesizes nothing.
    var serverReading = false {
        didSet { speaker?.held = serverReading }
    }

    private enum Keys {
        static let voice = "voice.english"
        static let speed = "voice.speed"
        // Named anew in 0.11.2, which leaves what "voice.readAloud" held behind: reading every reply
        // is off for everyone until Settings turns it on again.
        static let readAloud = "voice.readsEveryReply"
        static let interrupts = "voice.interrupts"
    }

    init(folder: URL, defaults: UserDefaults, models: VoiceModels? = nil,
         synthesizer: @escaping @MainActor (VoiceModels) -> any SpeechSynthesizer = { KokoroSynthesizer(directory: $0.directory(.englishSpeak)) },
         output: (() -> any AudioOutput)? = nil,
         hearer: @escaping @MainActor (URL) -> any Hearer = { ParakeetHearer(directory: $0) },
         input: (@MainActor () -> any SoundInput)? = nil,
         permission: @escaping @MainActor () async -> Bool = VoiceService.microphonePermission,
         detector: @escaping @MainActor (URL) -> any SpeechDetector = { SileroDetector(directory: $0) },
         talkAudio: (@MainActor () -> any TalkSound)? = nil) {
        makeDetector = detector
        makeTalkAudio = talkAudio ?? { TalkAudio(defaults: defaults) }
        interruptsByVoice = defaults.object(forKey: Keys.interrupts) as? Bool ?? true
        makeHearer = hearer
        makeInput = input
        self.permission = permission
        self.models = models ?? VoiceModels(folder: folder)
        self.defaults = defaults
        makeSynthesizer = synthesizer
        self.output = output
        let kept = defaults.string(forKey: Keys.voice)
        voice = Self.englishVoices.contains { $0.id == kept } ? kept! : Self.defaultVoice
        let speed = defaults.double(forKey: Keys.speed)
        self.speed = Self.speeds.contains(speed) ? speed : 1
        readAloud = defaults.bool(forKey: Keys.readAloud)
        // What earlier versions kept for Persian and for a choice of language.
        defaults.removeObject(forKey: "voice.persian")
        defaults.removeObject(forKey: "voice.hearing")
    }

    /// Baby Blue's hearer, made once.
    private func currentHearer() -> any Hearer {
        if let hearer { return hearer }
        let made = makeHearer(models.directory(.englishHear))
        hearer = made
        return made
    }

    /// Whether Baby Blue may use the microphone, asking macOS the first time.
    static func microphonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    static let microphoneRefused = "Baby Blue can't use the microphone. Allow it in System Settings › Privacy & Security › Microphone."

    // MARK: - Dictation

    /// The mic button: starts listening, `update` hearing the text as it grows, or stops and
    /// gives the final text. The hearing is offered first if it isn't here.
    func toggleDictation(_ update: @escaping (String) -> Void) {
        if let listener, listener.listening {
            Task { [weak self] in
                // Its last words go where the rest went, by the listener's own telling: told again
                // here, to what the button was given as it stopped, they were written twice.
                _ = await listener.stop()
                if self?.listener === listener { self?.listener = nil }
                self?.unloadLater()
            }
            return
        }
        whenReady(.englishHear) { [weak self] in
            Task { await self?.startDictation(update) }
        }
    }

    private func startDictation(_ update: @escaping (String) -> Void) async {
        dictationProblem = nil
        guard await permission() else {
            dictationProblem = Self.microphoneRefused
            return
        }
        // What is read aloud stops: Baby Blue mustn't hear itself.
        stop()
        unloading?.cancel()
        let listener = Listener(hearer: currentHearer(), input: makeInput?())
        listener.onText = update
        do {
            try listener.start()
            self.listener = listener
        } catch {
            VoiceLog.write("Dictation didn't start: \(VoiceLog.describe(error))")
            dictationProblem = error.localizedDescription
        }
    }

    // MARK: - Talk

    /// What Talk needs of the app: sending what was said, and whether a reply streams or a
    /// permission card asks.
    struct TalkApp {
        var send: @MainActor (String) -> Bool
        var replying: @MainActor () -> Bool
        var asking: @MainActor () -> String?
    }

    /// The packs Talk needs: Silero, the hearing, and the voice that answers.
    static let talkPacks: [VoicePack] = [.talk, .englishHear, .englishSpeak]

    /// The Talk button: starts a spoken conversation in the open chat, or ends the one under way.
    func toggleTalk(_ app: TalkApp) {
        if talking { return endTalk() }
        if let pack = Self.talkPacks.first(where: { models.state($0) != .ready }) {
            return offer(pack) { [weak self] in self?.toggleTalk(app) }
        }
        Task { await startTalk(app) }
    }

    private func startTalk(_ app: TalkApp) async {
        dictationProblem = nil
        guard await permission() else {
            dictationProblem = Self.microphoneRefused
            return
        }
        if let listener, listener.listening { _ = await listener.stop() }
        listener = nil
        stop()
        unloading?.cancel()
        let audio = makeTalkAudio()
        let speaker = startSpeaker()
        speaker.use(audio)
        // The voice loads while the user speaks first.
        speaker.warm()
        let hearer = currentHearer()
        let hooks = Talk.Hooks(
            send: app.send, replying: app.replying,
            speaking: { [weak self] in self?.speaking != nil },
            stopSpeaking: { [weak self] in self?.stop() },
            asking: app.asking,
            // Said within the reply being read, where one is: read on its own, it would end that
            // reading, and the rest of the reply would go unsaid.
            say: { [weak self] text in
                guard let self else { return }
                if let reading = streaming, self.speaker?.speaking == reading.id { self.speaker?.push([text]) } else { self.speaker?.speak(text, as: UUID()) }
            },
            // Interrupting by voice needs echo cancellation, or Baby Blue would interrupt itself.
            interrupts: { [weak self, weak audio] in (self?.interruptsByVoice ?? true) && (audio?.echoCancelled ?? false) },
            problem: { [weak self] in self?.dictationProblem = $0 })
        let notice = "I need your OK on screen."
        let talk = Talk(detector: makeDetector(models.directory(.talk)), hearer: hearer, input: audio, hooks: hooks, notice: notice)
        do {
            try talk.start()
            talkAudio = audio
            talkEchoCancelled = audio.echoCancelled
            // The microphone or the speakers changed: Talk goes on with them, or ends saying why.
            audio.rerouted = { [weak self, weak audio] error in
                guard let self, let audio, talkAudio === audio else { return }
                if let error {
                    endTalk()
                    dictationProblem = "Talk ended: the microphone or the speakers changed, and \(Brand.name) couldn't use them. \(error.localizedDescription)"
                } else {
                    talkEchoCancelled = audio.echoCancelled
                }
            }
            self.talk = talk
            listenForEscape()
        } catch {
            speaker.use(nil)
            VoiceLog.write("Talk didn't start: \(VoiceLog.describe(error))")
            dictationProblem = error.localizedDescription
        }
    }

    /// Ends the conversation: the microphone off, Baby Blue's voice stopped and back on its usual way out.
    func endTalk() {
        talk?.end()
        talk = nil
        talkAudio = nil
        speaker?.use(nil)
        unloadLater()
    }

    /// Another chat opened: what was read stops, and a conversation ends.
    func chatChanged() {
        stop()
        // Dictation too: its words go to the open chat's message box, over what that one holds.
        leftChat()
    }

    /// The window closed, or the Chat gave way to another part of it: nothing goes on listening
    /// where nothing on screen says so.
    func leftChat() {
        if talking { endTalk() }
        guard let listener, listener.listening else { return }
        Task { [weak self] in
            _ = await listener.stop()
            if self?.listener === listener { self?.listener = nil }
            self?.unloadLater()
        }
    }

    /// The speaker button under `message`: reads it, or stops it if it is the one being read.
    func toggle(_ id: UUID, text: String) {
        if speaking == id { return stop() }
        whenReady(.englishSpeak) { [weak self] in
            // The reply that streams is no longer the one read: its words would go on into this reading.
            self?.streaming = nil
            self?.startSpeaker().speak(text, as: id)
        }
    }

    /// The voice Settings plays a sample of now.
    var sampling: String? {
        guard let sample, speaking == sample.id else { return nil }
        return sample.voice
    }
    @ObservationIgnored private var sample: (id: UUID, voice: String)?

    /// Settings' play button by `voice`: plays its sample, at the speed chosen, or stops it.
    func toggleSample(_ voice: String) {
        if sampling == voice { return stop() }
        guard let chosen = Self.englishVoices.first(where: { $0.id == voice }) else { return }
        whenReady(.englishSpeak) { [weak self] in
            guard let self else { return }
            let id = UUID()
            self.sample = (id, voice)
            self.streaming = nil
            self.startSpeaker().speak(Self.sample(chosen), as: id, voice: voice)
        }
    }

    /// Loads the voice ahead of reading, as the pointer comes over a speaker button: Kokoro
    /// takes about a second to load, and leaves memory after five idle minutes.
    func warm() {
        guard anyVoiceReady else { return }
        let speaker = startSpeaker()
        speaker.warm()
        if speaking == nil { unloadLater() }
    }

    /// Whether some voice is here to read with.
    var anyVoiceReady: Bool { models.state(.englishSpeak) == .ready }

    /// A reply began to stream: read it as it comes, if replies are read aloud.
    func replyStarted(_ id: UUID) {
        // Read aloud when asked to, and always in Talk.
        guard readAloud || talking, anyVoiceReady else { return }
        streaming = (id, SpeechText())
        let speaker = startSpeaker()
        speaker.start(id)
        // Loaded while the model reads the prompt, ready for the first sentence.
        speaker.warm()
    }

    /// More of the reply that streams.
    func replyText(_ id: UUID, _ delta: String) {
        guard var reading = streaming, reading.id == id else { return }
        let sentences = reading.text.feed(delta)
        streaming = reading
        // Only into its own reading: another begun meanwhile is not this reply's.
        if speaker?.speaking == id { speaker?.push(sentences) }
    }

    /// The reply ended: what is left of it is read, unless it was stopped, which stops reading.
    func replyEnded(_ id: UUID, stopped: Bool) {
        serverReading = false
        guard var reading = streaming, reading.id == id else { return }
        streaming = nil
        if stopped { return stop() }
        speaker?.push(reading.text.finish())
        speaker?.finish()
    }

    /// Stops reading at once.
    func stop() {
        streaming = nil
        speaker?.stop()
    }

    // MARK: - Models

    /// Runs `action` once `pack` is here: at once, or after the user agrees to download it.
    func whenReady(_ pack: VoicePack, _ action: @escaping () -> Void) {
        if models.state(pack) == .ready { return action() }
        offer(pack, then: action)
    }

    private func offer(_ pack: VoicePack, then action: @escaping () -> Void) {
        afterDownload = action
        offered = pack
    }

    /// The user agreed: downloads the pack offered, then does what it was asked for.
    func acceptOffer() {
        guard let pack = offered else { return }
        Task { [weak self] in
            do {
                try await self?.models.download(pack)
                guard let self, self.offered == pack else { return }
                self.offered = nil
                let action = self.afterDownload
                self.afterDownload = nil
                action?()
            } catch {
                // The sheet shows why, from the models' state.
            }
        }
    }

    /// The user declined, or cancelled the download.
    func declineOffer() {
        if let pack = offered { models.cancel(pack) }
        offered = nil
        afterDownload = nil
        // Read Replies Aloud can't be on without a voice.
        if !anyVoiceReady, readAloud { readAloud = false }
    }

    // MARK: - The speaker

    private func startSpeaker() -> Speaker {
        unloading?.cancel()
        unloading = nil
        if let speaker { return speaker }
        let speaker = Speaker(synthesizer: makeSynthesizer(models), voice: voice,
                              speed: Float(speed), output: output?())
        speaker.held = serverReading
        // The transcript shows what is read; once nothing is, Kokoro leaves memory a while later.
        speaker.onSpeaking = { [weak self] id in
            self?.speakingChanged(id)
            if id == nil { self?.unloadLater() } else { self?.unloading?.cancel() }
        }
        speaker.onSounding = { [weak self] in
            guard let self, let id = self.speaking else { return }
            self.speakingChanged(id)
        }
        self.speaker = speaker
        listenForEscape()
        return speaker
    }

    private func unloadLater() {
        unloading?.cancel()
        unloading = Task { [weak self] in
            try? await Task.sleep(for: Self.idle)
            guard !Task.isCancelled, let self, self.speaking == nil, !self.dictating, !self.talking else { return }
            await self.speaker?.unload()
            await self.hearer?.unload()
        }
    }

    /// Esc stops reading, while something is read; otherwise it goes where it would.
    private func listenForEscape() {
        guard keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self else { return event }
            return self.escape() ? nil : event
        }
    }

    /// Esc: stops what is read; in a conversation with nothing read, ends it. Whether it did
    /// either: otherwise the key goes where it would. In Talk the voice stops first and the
    /// conversation goes on, as its bar says: where speaking can't interrupt, Esc is what can.
    func escape() -> Bool {
        if speaking != nil {
            stop()
            return true
        }
        guard talking else { return false }
        endTalk()
        return true
    }
}

extension VoicePack: Identifiable {
    var id: String { rawValue }
}
