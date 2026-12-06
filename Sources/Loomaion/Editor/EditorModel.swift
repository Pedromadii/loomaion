import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class EditorModel: ObservableObject {
    enum Status: Equatable {
        case editing
        case exporting(Double)
        case uploading(Double)
        case saved(URL)
        case uploaded(link: String, file: URL)
        case failed(String)
    }

    let rawURL: URL
    let player: AVPlayer
    @Published var title: String
    @Published var duration: Double = 0
    @Published var currentTime: Double = 0
    @Published var isPlaying = false
    @Published private(set) var removed: [ClosedRange<Double>] = []
    @Published var markIn: Double?
    @Published var markOut: Double?
    @Published var thumbnails: [NSImage] = []
    @Published var status: Status = .editing

    private var history: [[ClosedRange<Double>]] = []
    private var timeObserver: Any?
    private var exported: (url: URL, removed: [ClosedRange<Double>])?
    private let recentID = UUID()

    init(rawURL: URL, title: String) {
        self.rawURL = rawURL
        self.title = title
        self.player = AVPlayer(url: rawURL)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        Task { await load() }
    }

    var isBusy: Bool {
        switch status {
        case .exporting, .uploading: return true
        default: return false
        }
    }

    var isFinished: Bool {
        switch status {
        case .saved, .uploaded: return true
        default: return false
        }
    }

    // MARK: Loading

    private func load() async {
        let asset = AVURLAsset(url: rawURL)
        if let d = try? await asset.load(.duration) { duration = d.seconds }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 200)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        let count = 12
        var images: [NSImage] = []
        for i in 0..<count {
            let t = duration * (Double(i) + 0.5) / Double(count)
            if let result = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)) {
                let cg = result.image
                images.append(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
            }
        }
        thumbnails = images
    }

    // MARK: Ranges

    var keptRanges: [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var cursor = 0.0
        for r in removed {
            if r.lowerBound > cursor { result.append(cursor...r.lowerBound) }
            cursor = max(cursor, r.upperBound)
        }
        if cursor < duration { result.append(cursor...duration) }
        return result.filter { $0.upperBound - $0.lowerBound > 0.05 }
    }

    var keptDuration: Double {
        keptRanges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    var hasEdits: Bool { !removed.isEmpty }

    var selection: ClosedRange<Double>? {
        guard let a = markIn else { return nil }
        let b = markOut ?? currentTime
        let lo = min(a, b), hi = max(a, b)
        return hi - lo > 0.05 ? lo...hi : nil
    }

    private func addRemoved(_ range: ClosedRange<Double>) {
        let lo = max(0, range.lowerBound), hi = min(duration, range.upperBound)
        guard hi - lo > 0.05 else { return }
        history.append(removed)
        var all = (removed + [lo...hi]).sorted { $0.lowerBound < $1.lowerBound }
        var merged: [ClosedRange<Double>] = []
        for r in all {
            if let last = merged.last, r.lowerBound <= last.upperBound + 0.01 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        all = merged
        removed = all
    }

    func trimStartHere() {
        addRemoved(0...currentTime)
    }

    func trimEndHere() {
        addRemoved(currentTime...duration)
    }

    func setMarkIn() {
        markIn = currentTime
        markOut = nil
    }

    func setMarkOut() {
        if markIn == nil { markIn = 0 }
        markOut = currentTime
    }

    func deleteSelection() {
        guard let sel = selection else { return }
        addRemoved(sel)
        markIn = nil
        markOut = nil
    }

    func clearSelection() {
        markIn = nil
        markOut = nil
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        removed = previous
    }

    func resetEdits() {
        guard !removed.isEmpty else { return }
        history.append(removed)
        removed = []
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            let kept = keptRanges
            if let lastEnd = kept.last?.upperBound, currentTime >= lastEnd - 0.1, let first = kept.first {
                seek(to: first.lowerBound)
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(to seconds: Double) {
        let t = min(max(0, seconds), duration)
        currentTime = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        currentTime = seconds
        guard isPlaying else { return }
        // Skip the parts that were cut, so the preview matches the final video.
        if let r = removed.first(where: { seconds >= $0.lowerBound && seconds < $0.upperBound - 0.02 }) {
            if r.upperBound >= duration - 0.05 {
                player.pause()
                isPlaying = false
            } else {
                seek(to: r.upperBound)
            }
        } else if seconds >= duration - 0.02 {
            isPlaying = false
        }
    }

    // MARK: Output

    private func exportIfNeeded() async -> URL? {
        if let exported, exported.removed == removed, FileManager.default.fileExists(atPath: exported.url.path) {
            return exported.url
        }
        player.pause()
        isPlaying = false
        status = .exporting(0)
        let destination = Paths.uniqueExportURL(title: title)
        do {
            try await Exporter.export(source: rawURL, keptRanges: keptRanges, to: destination) { p in
                Task { @MainActor [weak self] in
                    guard let self, case .exporting = self.status else { return }
                    self.status = .exporting(p)
                }
            }
            if let old = exported?.url, old != destination { try? FileManager.default.removeItem(at: old) }
            exported = (destination, removed)
            return destination
        } catch {
            status = .failed(error.localizedDescription)
            return nil
        }
    }

    func saveLocally() async {
        guard let url = await exportIfNeeded() else { return }
        status = .saved(url)
        AppState.shared.addRecent(RecentRecording(id: recentID, title: title, date: Date(), link: nil, filePath: url.path))
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func upload() async {
        let auth = GoogleAuth.shared
        guard auth.isSignedIn else {
            WindowManager.shared.showSettings()
            Alerts.show("Conecta Google Drive", "Para subir vídeos, conecta tu cuenta de Google en Ajustes (solo hay que hacerlo una vez).")
            return
        }
        guard let file = await exportIfNeeded() else { return }
        status = .uploading(0)
        do {
            let link = try await DriveUploader.upload(
                file: file,
                name: file.lastPathComponent,
                makePublic: AppState.shared.makeLinkPublic
            ) { p in
                Task { @MainActor [weak self] in
                    guard let self, case .uploading = self.status else { return }
                    self.status = .uploading(p)
                }
            }
            copyToClipboard(link)
            status = .uploaded(link: link, file: file)
            AppState.shared.addRecent(RecentRecording(id: recentID, title: title, date: Date(), link: link, filePath: file.path))
            NSSound(named: "Glass")?.play()
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func backToEditing() {
        status = .editing
    }

    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Called when the window closes.
    func cleanup(deleteRaw: Bool) {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if deleteRaw { try? FileManager.default.removeItem(at: rawURL) }
    }
}
