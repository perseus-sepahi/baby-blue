// Added by the Baby Blue fork of Inco AI's Splash (Apache-2.0); see NOTICE.
import FluidAudio
import Foundation

/// What turns speech into text: Parakeet, or a fake in tests. Samples are 16 kHz mono.
protocol Hearer: Sendable {
    func text(of samples: [Float]) async throws -> String
    /// Frees what it holds in memory; the next words load it again.
    func unload() async
}

/// Parakeet TDT 0.6B v2, English, through FluidAudio, on the Neural Engine, from the English
/// hearing pack, with FluidAudio's own downloads off.
actor ParakeetHearer: Hearer {
    private let directory: URL
    private var manager: AsrManager?

    init(directory: URL) {
        self.directory = directory
    }

    func text(of samples: [Float]) async throws -> String {
        guard samples.contains(where: { abs($0) > 0.001 }) else { return "" }
        let manager = try await loaded()
        // Parakeet reads at least a second.
        let padded = samples.count < 16_000 ? samples + [Float](repeating: 0, count: 16_000 - samples.count) : samples
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(padded, decoderState: &state)
        return result.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func loaded() async throws -> AsrManager {
        if let manager { return manager }
        ModelHub.offlineMode = true
        let models = try await AsrModels.load(from: directory.appending(path: "parakeet-tdt-0.6b-v2", directoryHint: .isDirectory),
                                              version: .v2)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.manager = manager
        return manager
    }

    func unload() async {
        await manager?.cleanup()
        manager = nil
    }
}
