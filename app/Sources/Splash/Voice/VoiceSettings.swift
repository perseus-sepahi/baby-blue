// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import SwiftUI

/// Settings › Voice: reading replies aloud, the English voice and its speed, and the voice files
/// on this Mac.
struct VoiceSettings: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var voice = state.voice
        let ready = voice.models.state(.englishSpeak) == .ready
        Form {
            Section {
                Toggle("Read every reply aloud, as it's written", isOn: $voice.readAloud)
                    .disabled(!voice.anyVoiceReady)
            } header: {
                Text("Read Aloud")
            } footer: {
                Text(voice.anyVoiceReady ? "Off, a reply is read when you click the speaker button under it. Esc stops reading."
                                         : "Download the voice files below first.")
                    .foregroundStyle(.secondary)
            }
            ForEach(["American", "British"], id: \.self) { accent in
                Section {
                    ForEach(VoiceService.englishVoices.filter { $0.accent == accent }) { option in
                        VoiceRow(option: option, ready: ready)
                    }
                } header: {
                    Text("\(accent) Voices")
                } footer: {
                    if accent == "British" {
                        Text(ready ? "Click a voice to choose it, or ▶ to hear it first. Grades are Kokoro's own, A best."
                                   : "Download the voices below to hear them.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Speed") {
                HStack {
                    Slider(value: $voice.speed, in: VoiceService.speeds, step: 0.05)
                    Text(String(format: "%.2f×", voice.speed))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: Zoom.width(46), alignment: .trailing)
                }
            }
            Section {
                Toggle("Interrupt Baby Blue by speaking", isOn: $voice.interruptsByVoice)
            } header: {
                Text("Dictation and Talk")
            } footer: {
                Text("The mic button in the message box, or ⇧⌘D, turns what you say into text to edit and send. The Talk button holds a spoken conversation: Baby Blue answers aloud and listens again, and Esc ends it. Speaking over Baby Blue stops its voice, never its work; if it hears itself through your speakers, turn interrupting off, and it waits while it speaks. Parakeet (CC-BY-4.0, NVIDIA) hears English; Silero (MIT) tells when you stop.")
                    .foregroundStyle(.secondary)
            }
            Section {
                VoicePackRow(pack: .englishSpeak)
                VoicePackRow(pack: .englishHear)
                VoicePackRow(pack: .talk)
            } header: {
                Text("Voice Files")
            } footer: {
                Text("Downloaded once from Hugging Face, checked file by file, then used offline: what Baby Blue reads and hears stays on this Mac. Kokoro (Apache-2.0), Parakeet and Silero run on the Neural Engine through FluidAudio.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 720)
    }

}

/// One voice in Settings: clicked, it's the voice Baby Blue reads with; its play button plays it.
struct VoiceRow: View {
    @Environment(AppState.self) private var state
    let option: VoiceService.Voice
    let ready: Bool

    var body: some View {
        let voice = state.voice
        let chosen = voice.voice == option.id
        let playing = voice.sampling == option.id
        HStack(spacing: 10) {
            Button {
                voice.voice = option.id
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : .secondary)
                        .font(.body)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(option.name)
                        Text("\(option.woman ? "Woman" : "Man") · grade \(option.grade)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityHint("Reads replies in this voice")
            Button {
                voice.toggleSample(option.id)
            } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(ready ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .disabled(!ready)
            .help(playing ? "Stop" : "Hear \(option.name)")
            .accessibilityLabel(playing ? "Stop \(option.name)" : "Hear \(option.name)")
        }
    }
}

/// A voice pack: its size, its state, and what can be done with it.
struct VoicePackRow: View {
    @Environment(AppState.self) private var state
    let pack: VoicePack

    var body: some View {
        let models = state.voice.models
        let size = ByteCountFormatter.string(fromByteCount: models.size(pack), countStyle: .file)
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(models.manifest.packs[pack.rawValue]?.title ?? pack.rawValue)
                Group {
                    switch models.state(pack) {
                    case .missing: Text("Not downloaded · \(size)")
                    case .downloading(let done): Text("Downloading… \(Int(done * 100))% of \(size)")
                    case .ready: Text("On this Mac · \(ByteCountFormatter.string(fromByteCount: models.bytesOnDisk(pack), countStyle: .file))")
                    case .failed(let why): Text(why).foregroundStyle(.red)
                    }
                }
                .font(Zoom.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            switch models.state(pack) {
            case .missing, .failed:
                Button("Download") { Task { try? await models.download(pack) } }
            case .downloading:
                Button("Cancel") { models.cancel(pack) }
            case .ready:
                Button("Remove", role: .destructive) {
                    state.voice.stop()
                    models.remove(pack)
                    if !state.voice.anyVoiceReady { state.voice.readAloud = false }
                }
            }
        }
    }
}

/// Asks before a voice pack downloads, the first time a voice is needed, and shows it coming.
struct VoiceDownloadSheet: View {
    @Environment(AppState.self) private var state
    let pack: VoicePack

    var body: some View {
        let models = state.voice.models
        let size = ByteCountFormatter.string(fromByteCount: models.size(pack), countStyle: .file)
        VStack(alignment: .leading, spacing: 14) {
            Text(Self.title(pack))
                .font(Zoom.title3.weight(.semibold))
            Text(Self.explanation(pack, size: size))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            switch models.state(pack) {
            case .downloading(let done):
                ProgressView(value: done) { Text("Downloading… \(Int(done * 100))%").font(Zoom.callout) }
            case .failed(let why):
                Text(why).foregroundStyle(.red).font(Zoom.callout)
            default:
                EmptyView()
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { state.voice.declineOffer() }
                    .keyboardShortcut(.cancelAction)
                switch models.state(pack) {
                case .downloading:
                    EmptyView()
                case .failed:
                    Button("Try Again") { state.voice.acceptOffer() }.keyboardShortcut(.defaultAction)
                default:
                    Button("Download") { state.voice.acceptOffer() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    static func title(_ pack: VoicePack) -> String {
        switch pack {
        case .englishSpeak: "Download Baby Blue's voices?"
        case .englishHear: "Download Baby Blue's hearing?"
        case .talk: "Download Talk mode?"
        }
    }

    static func explanation(_ pack: VoicePack, size: String) -> String {
        let after = "Every file is checked, and then it works offline."
        switch pack {
        case .englishSpeak:
            return "To read replies aloud, Baby Blue needs its voices: \(size), once, from Hugging Face. \(after) What Baby Blue reads stays on this Mac."
        case .englishHear:
            return "To turn what you say into text, Baby Blue needs Parakeet, which hears English and 24 European languages: \(size), once, from Hugging Face. \(after) What you say never leaves this Mac and is never saved."
        case .talk:
            return "To hold a spoken conversation, Baby Blue needs Silero, which tells when you start and stop speaking: \(size), once, from Hugging Face. \(after)"
        }
    }
}

/// The composer's mic button: dictation on and off (⇧⌘D), the glyph swelling with the voice, and
/// its context menu the language Baby Blue listens for.
struct DictationButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var voice = state.voice
        let listening = voice.dictating
        Button { state.toggleDictation() } label: {
            Image(systemName: listening ? "mic.fill" : "mic")
                .font(.system(size: Zoom.scaled(13)))
                .foregroundStyle(listening ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                .scaleEffect(listening ? 1 + CGFloat(voice.dictationLevel) * 0.35 : 1)
                .animation(.easeOut(duration: 0.12), value: voice.dictationLevel)
                .frame(width: Zoom.width(22), height: Zoom.width(22))
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .help(listening ? "Stop Dictation (⇧⌘D)" : "Dictate (⇧⌘D)")
        .accessibilityLabel(listening ? "Stop Dictation" : "Dictate")
        .alert("Dictation", isPresented: Binding(get: { voice.dictationProblem != nil }, set: { if !$0 { voice.dictationProblem = nil } })) {
            if voice.dictationProblem == VoiceService.microphoneRefused {
                Button("Open Microphone Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(voice.dictationProblem ?? "")
        }
    }
}

/// The composer's Talk button: a spoken conversation in the open chat, on and off.
struct TalkButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let talking = state.voice.talking
        Button { state.toggleTalk() } label: {
            Image(systemName: talking ? "waveform.circle.fill" : "waveform")
                .font(.system(size: Zoom.scaled(13)))
                .foregroundStyle(talking ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: Zoom.width(22), height: Zoom.width(22))
        }
        .disabled(state.voice.dictating)
        .help(talking ? "End Talk (Esc, once \(Brand.name) is quiet)" : "Talk with \(Brand.name)")
        .accessibilityLabel(talking ? "End Talk" : "Talk")
    }
}

/// In place of the message box during a conversation: Baby Blue's state, how loud the user is, what
/// it last heard, the language it listens for, and End.
struct TalkBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var voice = state.voice
        let talk = voice.talk
        HStack(spacing: 10) {
            Circle()
                .fill(Self.color(talk?.phase))
                .frame(width: Zoom.width(10), height: Zoom.width(10))
                .scaleEffect(talk?.phase == .listening ? 1 + CGFloat(talk?.level ?? 0) * 0.8 : 1)
                .animation(.easeOut(duration: 0.12), value: talk?.level)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.words(talk?.phase, interruptible: voice.talkEchoCancelled && voice.interruptsByVoice))
                    .font(Zoom.body)
                if !voice.talkEchoCancelled {
                    Text("No echo cancellation here: \(Brand.name) listens while it's quiet. Esc stops its voice.")
                        .font(Zoom.callout)
                        .foregroundStyle(.secondary)
                } else if let heard = talk?.lastHeard, !heard.isEmpty {
                    Text("“\(heard)”")
                        .font(Zoom.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Button("End") { voice.endTalk() }
                .keyboardShortcut(.cancelAction)
        }
        .frame(minHeight: Zoom.width(40))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Talk: \(Self.words(talk?.phase, interruptible: voice.talkEchoCancelled && voice.interruptsByVoice))")
    }

    static func words(_ phase: Talk.Phase?, interruptible: Bool = true) -> String {
        switch phase {
        case .listening?, nil: "Listening…"
        case .hearing?: "Hearing what you said…"
        case .waiting?: "\(Brand.name) is working…"
        case .speaking?: interruptible ? "Speaking — talk or press Esc to interrupt" : "Speaking — Esc to stop"
        case .queued?: "Sending when \(Brand.name) finishes"
        case .held?: "Waiting for your OK on screen"
        }
    }

    static func color(_ phase: Talk.Phase?) -> Color {
        switch phase {
        case .listening?, nil: .red
        case .held?: .orange
        default: .accentColor
        }
    }
}
