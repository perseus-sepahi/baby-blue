// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import CryptoKit
import FluidAudio
import Foundation
import Observation

/// The voice models Baby Blue downloads, as voice-models.json lists them (dev/tools/voice_manifest.py
/// writes it): for each pack, every file from a pinned Hugging Face revision, its size, SHA-256,
/// and where it goes in the pack's folder.
struct VoiceManifest: Decodable, Sendable {
    struct File: Decodable, Sendable, Equatable {
        let url: URL
        let path: String
        let size: Int64
        let sha256: String
        /// What becomes of it once checked: `kokoroVoice`, a Kokoro voice's JSON turned into the
        /// flat voice pack FluidAudio loads, written at `path`.
        var convert: String?
    }

    struct Pack: Decodable, Sendable {
        let title: String
        let files: [File]
        let bytes: Int64
        /// The voices it speaks with, for a pack that speaks.
        var voices: [String]?

        /// What it is as downloaded: its files' hashes, which a finished download writes beside it.
        var digest: String {
            let joined = files.map { "\($0.path) \($0.sha256)" }.joined(separator: "\n")
            return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    let version: Int
    let packs: [String: Pack]

    /// The manifest the app ships.
    static let bundled: VoiceManifest = {
        guard let url = Bundle.module.url(forResource: "voice-models", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(VoiceManifest.self, from: data)
        else { return VoiceManifest(version: 1, packs: [:]) }
        return manifest
    }()
}

/// The packs of voice models, each downloaded on first use.
enum VoicePack: String, CaseIterable, Sendable {
    /// Kokoro and its English voices.
    case englishSpeak = "english-speak"
    /// Parakeet v2, which hears English.
    case englishHear = "english-hear"
    /// Silero, which tells speech from silence in Talk mode.
    case talk = "talk"

    /// Packs earlier versions downloaded that Baby Blue no longer uses: the Persian voice and hearing.
    static let retired = ["persian-speak", "persian-hear"]
}

/// The voice models on this Mac: each pack downloaded once, every file checked against the
/// manifest's hash, into its own folder under `folder`, which FluidAudio then loads offline.
@MainActor @Observable
final class VoiceModels {
    enum State: Equatable {
        case missing
        /// Downloading, so much of it done, from 0 to 1.
        case downloading(Double)
        case ready
        case failed(String)
    }

    let folder: URL
    let manifest: VoiceManifest
    @ObservationIgnored private let session: URLSession
    private(set) var states: [VoicePack: State] = [:]
    @ObservationIgnored private var downloads: [VoicePack: Task<Void, any Error>] = [:]

    init(folder: URL, manifest: VoiceManifest = .bundled, session: URLSession = .shared) {
        self.folder = folder
        self.manifest = manifest
        self.session = session
        for pack in VoicePack.allCases {
            states[pack] = Self.isComplete(pack, in: folder, manifest: manifest) ? .ready : .missing
        }
        Self.removeStale(in: folder, manifest: manifest)
    }

    /// Lets go of what no pack of this version uses: retired packs, and a pack downloaded for an
    /// earlier manifest (as English hearing was Parakeet v3), which the next download replaces whole.
    nonisolated static func removeStale(in folder: URL, manifest: VoiceManifest) {
        let manager = FileManager.default
        for name in VoicePack.retired {
            for suffix in ["", ".partial"] {
                let url = folder.appending(path: name + suffix, directoryHint: .isDirectory)
                if manager.fileExists(atPath: url.path) { try? manager.removeItem(at: url) }
            }
        }
        for pack in VoicePack.allCases where !isComplete(pack, in: folder, manifest: manifest) {
            let url = folder.appending(path: pack.rawValue, directoryHint: .isDirectory)
            if manager.fileExists(atPath: url.appending(path: completeMarker).path) { try? manager.removeItem(at: url) }
        }
    }

    func state(_ pack: VoicePack) -> State { states[pack] ?? .missing }

    /// The folder FluidAudio loads `pack` from.
    func directory(_ pack: VoicePack) -> URL { folder.appending(path: pack.rawValue, directoryHint: .isDirectory) }

    /// What `pack` takes to download, in bytes.
    func size(_ pack: VoicePack) -> Int64 { manifest.packs[pack.rawValue]?.bytes ?? 0 }

    /// Downloads `pack` if it isn't here, and returns once it is; a download under way is joined.
    func download(_ pack: VoicePack) async throws {
        if state(pack) == .ready { return }
        if let running = downloads[pack] { return try await running.value }
        guard let files = manifest.packs[pack.rawValue] else { throw Failure("Baby Blue has no \(pack.rawValue) voice pack.") }
        let (folder, session) = (folder, session)
        states[pack] = .downloading(0)
        let task = Task { [weak self] in
            try await Self.fetch(files, of: pack, into: folder, session: session) { done in
                Task { @MainActor in
                    if case .downloading? = self?.states[pack] { self?.states[pack] = .downloading(done) }
                }
            }
        }
        downloads[pack] = task
        defer { downloads[pack] = nil }
        do {
            try await task.value
            states[pack] = .ready
        } catch {
            // Cancelled is no failure: the system's download says so in its own words (URLError),
            // which showed in red as if it had gone wrong.
            if task.isCancelled || Self.isCancellation(error) {
                states[pack] = .missing
                throw CancellationError()
            }
            states[pack] = .failed(error.localizedDescription)
            throw error
        }
    }

    /// Whether `error` is a download stopped on purpose, as Swift or the system's download says it.
    nonisolated static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled || (error as NSError).code == NSURLErrorCancelled && (error as NSError).domain == NSURLErrorDomain
    }

    /// Stops `pack`'s download; what it fetched stays, for the next to go on from.
    func cancel(_ pack: VoicePack) {
        downloads[pack]?.cancel()
    }

    /// Deletes `pack` from this Mac.
    func remove(_ pack: VoicePack) {
        cancel(pack)
        try? FileManager.default.removeItem(at: directory(pack))
        try? FileManager.default.removeItem(at: Self.staging(pack, in: folder))
        states[pack] = .missing
    }

    /// The bytes `pack` takes on this Mac.
    func bytesOnDisk(_ pack: VoicePack) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: directory(pack), includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // MARK: - Downloading

    private nonisolated static let completeMarker = ".complete"

    /// Whether `pack` is in `folder` as the manifest has it now.
    nonisolated static func isComplete(_ pack: VoicePack, in folder: URL, manifest: VoiceManifest) -> Bool {
        guard let files = manifest.packs[pack.rawValue] else { return false }
        let marker = folder.appending(path: pack.rawValue).appending(path: completeMarker)
        return (try? String(contentsOf: marker, encoding: .utf8)) == files.digest
    }

    nonisolated static func staging(_ pack: VoicePack, in folder: URL) -> URL {
        folder.appending(path: pack.rawValue + ".partial", directoryHint: .isDirectory)
    }

    /// Downloads every file of `files` into a staging folder, six at a time, going on from what an
    /// earlier try left there, checks each hash, turns voices' JSON into voice packs, and then puts
    /// the folder in place with its marker. `progress` hears the share done, by bytes.
    nonisolated static func fetch(_ files: VoiceManifest.Pack, of pack: VoicePack, into folder: URL, session: URLSession,
                                  progress: @escaping @Sendable (Double) -> Void) async throws {
        let manager = FileManager.default
        let staging = staging(pack, in: folder)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        let tally = Tally(total: max(files.bytes, 1), report: progress)
        var waiting: [VoiceManifest.File] = []
        for file in files.files {
            let target = staging.appending(path: file.path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A file an earlier try finished is kept: its download sits beside it, checked.
            if Self.matches(Self.downloaded(file, at: target), file) && manager.fileExists(atPath: target.path) {
                tally.set(file.path, file.size)
            } else {
                waiting.append(file)
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = waiting.makeIterator()
            func add(_ file: VoiceManifest.File) {
                group.addTask {
                    let target = staging.appending(path: file.path)
                    let downloaded = Self.downloaded(file, at: target)
                    try await Self.download(file, to: downloaded, session: session) { bytes in tally.set(file.path, bytes) }
                    if file.convert == "kokoroVoice" {
                        let pack = try KokoroAneVoicePack.load(fromJSON: Data(contentsOf: downloaded))
                        try pack.binaryData.write(to: target, options: .atomic)
                    }
                    tally.set(file.path, file.size)
                }
            }
            for _ in 0..<6 { if let file = next.next() { add(file) } }
            while try await group.next() != nil {
                try Task.checkCancellation()
                if let file = next.next() { add(file) }
            }
        }
        try files.digest.write(to: staging.appending(path: completeMarker), atomically: true, encoding: .utf8)
        let destination = folder.appending(path: pack.rawValue, directoryHint: .isDirectory)
        try? manager.removeItem(at: destination)
        try manager.moveItem(at: staging, to: destination)
    }

    /// Where `file` is downloaded to: its place, or beside it for one turned into something else.
    private nonisolated static func downloaded(_ file: VoiceManifest.File, at target: URL) -> URL {
        file.convert == nil ? target : target.appendingPathExtension("download")
    }

    /// Whether `url` holds `file`: its size, then its hash.
    nonisolated static func matches(_ url: URL, _ file: VoiceManifest.File) -> Bool {
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64, size == file.size
        else { return false }
        return (try? sha256(of: url)) == file.sha256
    }

    nonisolated static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads `file` to `url` as the system downloads, reporting the bytes as they come, and
    /// keeps it only if its size and hash are the manifest's.
    nonisolated static func download(_ file: VoiceManifest.File, to url: URL, session: URLSession,
                                     progress: @escaping @Sendable (Int64) -> Void) async throws {
        let part = url.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        let transfer = Transfer()
        let response: URLResponse? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.downloadTask(with: file.url) { downloaded, response, error in
                    // The downloaded file is gone once this returns: it is moved first.
                    if let downloaded, error == nil {
                        do {
                            try FileManager.default.moveItem(at: downloaded, to: part)
                            continuation.resume(returning: response)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    } else {
                        continuation.resume(throwing: error ?? URLError(.unknown))
                    }
                }
                transfer.start(task, progress: progress)
            }
        } onCancel: {
            transfer.cancel()
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: part)
            throw Failure("The voice download stopped: the server answered \(http.statusCode) for \(file.path).")
        }
        guard Self.matches(part, file) else {
            try? FileManager.default.removeItem(at: part)
            throw Failure("A voice file didn't match what Baby Blue expects (\(file.path)), so it wasn't kept.")
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
        progress(file.size)
    }
}

/// The bytes each file of a pack has come to, summed for its progress.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: [String: Int64] = [:]
    private var reported = ContinuousClock.now - .seconds(1)
    private let total: Int64
    private let report: @Sendable (Double) -> Void

    init(total: Int64, report: @escaping @Sendable (Double) -> Void) {
        self.total = total
        self.report = report
    }

    func set(_ file: String, _ count: Int64) {
        let share: Double? = lock.withLock {
            bytes[file] = count
            guard ContinuousClock.now - reported > .milliseconds(100) else { return nil }
            reported = .now
            return Double(bytes.values.reduce(0, +)) / Double(total)
        }
        if let share { report(min(share, 1)) }
    }
}

/// A download task, its progress watched, which a cancelled download cancels.
private final class Transfer: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var watch: NSKeyValueObservation?
    private var cancelled = false

    func start(_ task: URLSessionDownloadTask, progress: @escaping @Sendable (Int64) -> Void) {
        let cancelled = lock.withLock {
            self.task = task
            watch = task.progress.observe(\.completedUnitCount) { done, _ in progress(done.completedUnitCount) }
            return self.cancelled
        }
        if cancelled { task.cancel() } else { task.resume() }
    }

    func cancel() {
        let task = lock.withLock {
            cancelled = true
            return self.task
        }
        task?.cancel()
    }
}
