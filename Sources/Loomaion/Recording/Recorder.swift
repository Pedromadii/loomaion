import AppKit
import AVFoundation
import ScreenCaptureKit

struct RecorderConfig {
    var displayID: CGDirectDisplayID?
    var quality: VideoQuality
    var systemAudio: Bool
    var microphone: Bool
    var microphoneID: String?
    /// Window of our own app that must still appear in the recording (the camera bubble).
    var keepWindowID: CGWindowID?
}

enum RecorderError: LocalizedError {
    case noDisplay
    case nothingRecorded
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No se encontró ninguna pantalla para grabar."
        case .nothingRecorded: return "No se llegó a grabar nada."
        case .writerFailed(let msg): return "No se pudo guardar el vídeo. \(msg)"
        }
    }
}

/// Captures the screen (with the camera bubble window on top, like Loom), system audio and
/// microphone with ScreenCaptureKit, and writes everything to a .mov with AVAssetWriter.
/// Supports pause/resume by shifting timestamps so the paused gap disappears.
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onUnexpectedStop: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "loomaion.capture", qos: .userInitiated)
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var micInput: AVAssetWriterInput?
    private var outputURL: URL?

    // State below is only touched on `queue`.
    private var sessionStarted = false
    private var sessionStartTime: CMTime = .invalid
    private var isPaused = false
    private var needsResumeAdjust = false
    private var lastSourceEnd: CMTime = .invalid
    private var timeOffset: CMTime = .zero
    private var stopping = false
    private var lastVideoPTS: CMTime = .invalid
    private var lastSystemPTS: CMTime = .invalid
    private var lastMicPTS: CMTime = .invalid

    // MARK: - Public API

    func start(_ config: RecorderConfig, output url: URL) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == config.displayID }) ?? content.displays.first else {
            throw RecorderError.noDisplay
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let ownApp = content.applications.first { $0.processID == pid }
        let keep = content.windows.filter { window in
            guard let id = config.keepWindowID else { return false }
            return window.windowID == id
        }
        let filter: SCContentFilter
        if let ownApp {
            // Hide every window of Loomaion (menu, controls, countdown) except the camera bubble.
            filter = SCContentFilter(display: display, excludingApplications: [ownApp], exceptingWindows: keep)
        } else {
            filter = SCContentFilter(display: display, excludingWindows: [])
        }

        // Output size.
        let scale = Double(filter.pointPixelScale)
        var width = Double(filter.contentRect.width) * scale
        var height = Double(filter.contentRect.height) * scale
        if width <= 0 || height <= 0 {
            width = Double(display.width) * 2
            height = Double(display.height) * 2
        }
        if config.quality == .hd1080 {
            let factor = min(1.0, 1920.0 / width, 1200.0 / height)
            width *= factor
            height *= factor
        }
        let w = max(2, Int(width) & ~1)
        let h = max(2, Int(height) & ~1)
        let bitrate = min(Double(w * h) * 30 * 0.12, 24_000_000)

        let cfg = SCStreamConfiguration()
        cfg.width = w
        cfg.height = h
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = true
        cfg.queueDepth = 8
        cfg.capturesAudio = config.systemAudio
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = 48_000
        cfg.channelCount = 2
        cfg.captureMicrophone = config.microphone
        if config.microphone {
            cfg.microphoneCaptureDeviceID = config.microphoneID
        }

        // Writer.
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(bitrate),
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(vInput) else { throw RecorderError.writerFailed("Vídeo no compatible.") }
        writer.add(vInput)

        var sInput: AVAssetWriterInput?
        if config.systemAudio {
            let input = Self.makeAudioInput(channels: 2, bitrate: 128_000)
            if writer.canAdd(input) { writer.add(input); sInput = input }
        }
        var mInput: AVAssetWriterInput?
        if config.microphone {
            let input = Self.makeAudioInput(channels: 1, bitrate: 96_000)
            if writer.canAdd(input) { writer.add(input); mInput = input }
        }

        guard writer.startWriting() else {
            throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "")
        }

        queue.sync {
            self.writer = writer
            self.videoInput = vInput
            self.systemAudioInput = sInput
            self.micInput = mInput
            self.outputURL = url
            self.resetTimingState()
        }

        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if config.systemAudio {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        if config.microphone {
            try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        }
        self.stream = stream

        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func pause() {
        queue.async { self.isPaused = true }
    }

    func resume() {
        queue.async {
            self.isPaused = false
            self.needsResumeAdjust = true
        }
    }

    /// Stops capture and finalizes the file. Returns the raw .mov URL.
    func stop() async throws -> URL {
        let stream = self.stream
        self.stream = nil
        if let stream { try? await stream.stopCapture() }

        let (writer, url, started) = queue.sync { () -> (AVAssetWriter?, URL?, Bool) in
            self.stopping = true
            if self.sessionStarted {
                self.videoInput?.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micInput?.markAsFinished()
            }
            return (self.writer, self.outputURL, self.sessionStarted)
        }
        defer { queue.sync { self.clear() } }

        guard let writer, let url else { throw RecorderError.nothingRecorded }
        guard started, writer.status == .writing else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw RecorderError.nothingRecorded
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "")
        }
        return url
    }

    /// Stops capture and throws the recording away.
    func cancel() async {
        let stream = self.stream
        self.stream = nil
        if let stream { try? await stream.stopCapture() }
        let (writer, url) = queue.sync { () -> (AVAssetWriter?, URL?) in
            self.stopping = true
            return (self.writer, self.outputURL)
        }
        writer?.cancelWriting()
        if let url { try? FileManager.default.removeItem(at: url) }
        queue.sync { self.clear() }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, !stopping, let writer, writer.status == .writing else { return }

        if type == .screen {
            guard
                let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                let rawStatus = attachments.first?[.status] as? Int,
                SCFrameStatus(rawValue: rawStatus) == .complete
            else { return }
        }

        let pts = sampleBuffer.presentationTimeStamp
        guard pts.isValid, !isPaused else { return }

        if needsResumeAdjust {
            needsResumeAdjust = false
            if lastSourceEnd.isValid, pts > lastSourceEnd {
                timeOffset = timeOffset + (pts - lastSourceEnd)
            }
        }

        if !sessionStarted {
            guard type == .screen else { return }
            writer.startSession(atSourceTime: pts)
            sessionStarted = true
            sessionStartTime = pts
        }
        guard pts >= sessionStartTime else { return }

        let duration = sampleBuffer.duration
        let end = duration.isValid ? pts + duration : pts
        if !lastSourceEnd.isValid || end > lastSourceEnd { lastSourceEnd = end }

        let buffer: CMSampleBuffer
        if timeOffset == .zero {
            buffer = sampleBuffer
        } else {
            guard let shifted = Self.shift(sampleBuffer, by: timeOffset) else { return }
            buffer = shifted
        }
        let adjusted = buffer.presentationTimeStamp

        switch type {
        case .screen:
            guard let input = videoInput, input.isReadyForMoreMediaData else { return }
            if lastVideoPTS.isValid, adjusted <= lastVideoPTS { return }
            if input.append(buffer) { lastVideoPTS = adjusted }
        case .audio:
            guard let input = systemAudioInput, input.isReadyForMoreMediaData else { return }
            if lastSystemPTS.isValid, adjusted <= lastSystemPTS { return }
            if input.append(buffer) { lastSystemPTS = adjusted }
        case .microphone:
            guard let input = micInput, input.isReadyForMoreMediaData else { return }
            if lastMicPTS.isValid, adjusted <= lastMicPTS { return }
            if input.append(buffer) { lastMicPTS = adjusted }
        @unknown default:
            break
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // e.g. the user pressed "Stop sharing" in the system menu bar.
        onUnexpectedStop?()
    }

    // MARK: - Helpers

    private static func makeAudioInput(channels: Int, bitrate: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitrate
        ])
        input.expectsMediaDataInRealTime = true
        return input
    }

    private static func shift(_ buffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard var timings = try? buffer.sampleTimingInfos() else { return nil }
        for i in timings.indices {
            timings[i].presentationTimeStamp = timings[i].presentationTimeStamp - offset
            if timings[i].decodeTimeStamp.isValid {
                timings[i].decodeTimeStamp = timings[i].decodeTimeStamp - offset
            }
        }
        return try? CMSampleBuffer(copying: buffer, withNewTiming: timings)
    }

    private func resetTimingState() {
        sessionStarted = false
        sessionStartTime = .invalid
        isPaused = false
        needsResumeAdjust = false
        lastSourceEnd = .invalid
        timeOffset = .zero
        stopping = false
        lastVideoPTS = .invalid
        lastSystemPTS = .invalid
        lastMicPTS = .invalid
    }

    private func clear() {
        writer = nil
        videoInput = nil
        systemAudioInput = nil
        micInput = nil
        outputURL = nil
        resetTimingState()
    }
}
