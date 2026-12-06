import AVFoundation

enum ExportError: LocalizedError {
    case empty
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "El vídeo quedó vacío después de los cortes."
        case .failed(let msg): return "No se pudo exportar el vídeo. \(msg)"
        }
    }
}

enum Exporter {
    /// Builds a composition with only the kept ranges and exports it as MP4.
    /// Microphone and system audio tracks are mixed down into a single track.
    static func export(
        source: URL,
        keptRanges: [ClosedRange<Double>],
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        let ranges = keptRanges.map {
            CMTimeRange(
                start: CMTime(seconds: $0.lowerBound, preferredTimescale: 600),
                end: CMTime(seconds: $0.upperBound, preferredTimescale: 600)
            )
        }
        guard !ranges.isEmpty else { throw ExportError.empty }

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var audioParams: [AVMutableAudioMixInputParameters] = []

        for (index, sourceTrack) in (videoTracks + audioTracks).enumerated() {
            let isVideo = index < videoTracks.count
            guard let track = composition.addMutableTrack(
                withMediaType: isVideo ? .video : .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }

            let trackRange = try await sourceTrack.load(.timeRange)
            var cursor = CMTime.zero
            for range in ranges {
                let part = range.intersection(trackRange)
                if !part.isEmpty, part.duration.seconds > 0.001 {
                    let at = cursor + (part.start - range.start)
                    try track.insertTimeRange(part, of: sourceTrack, at: at)
                }
                cursor = cursor + range.duration
            }

            if isVideo {
                track.preferredTransform = try await sourceTrack.load(.preferredTransform)
            } else {
                let params = AVMutableAudioMixInputParameters(track: track)
                params.setVolume(1.0, at: .zero)
                audioParams.append(params)
            }
        }

        try? FileManager.default.removeItem(at: destination)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.failed("Formato no compatible.")
        }
        if !audioParams.isEmpty {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioParams
            session.audioMix = mix
        }
        session.shouldOptimizeForNetworkUse = true

        let monitor = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case .exporting(let p) = state {
                    progress(p.fractionCompleted)
                }
            }
        }
        defer { monitor.cancel() }

        do {
            try await session.export(to: destination, as: .mp4)
        } catch {
            throw ExportError.failed(error.localizedDescription)
        }
        progress(1)
    }
}
