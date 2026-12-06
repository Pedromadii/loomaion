import AppKit
import AVFoundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    enum Phase: Equatable {
        case idle
        case countdown(Int)
        case recording
        case paused
        case finishing
    }

    // MARK: Live state
    @Published var phase: Phase = .idle
    @Published var elapsed: TimeInterval = 0
    @Published var cameras: [DeviceOption] = []
    @Published var microphones: [DeviceOption] = []
    @Published var displays: [DisplayOption] = []
    @Published var recent: [RecentRecording] = []
    @Published var bubbleVisible = false

    // MARK: Preferences (persisted)
    private let defaults = UserDefaults.standard

    @Published var scene: RecordingScene {
        didSet {
            defaults.set(scene.rawValue, forKey: "scene")
            if !scene.usesCamera, bubbleVisible, !isRecording { hideBubble() }
        }
    }
    @Published var cameraID: String? {
        didSet {
            defaults.set(cameraID, forKey: "cameraID")
            if bubbleVisible { showBubble() }
        }
    }
    @Published var microphoneEnabled: Bool { didSet { defaults.set(microphoneEnabled, forKey: "microphoneEnabled") } }
    @Published var microphoneID: String? { didSet { defaults.set(microphoneID, forKey: "microphoneID") } }
    @Published var systemAudioEnabled: Bool { didSet { defaults.set(systemAudioEnabled, forKey: "systemAudioEnabled") } }
    @Published var displayID: CGDirectDisplayID? {
        didSet {
            if let displayID { defaults.set(Int(displayID), forKey: "displayID") } else { defaults.removeObject(forKey: "displayID") }
        }
    }
    @Published var bubbleSize: BubbleSize {
        didSet {
            defaults.set(bubbleSize.rawValue, forKey: "bubbleSize")
            bubble.apply(size: bubbleSize)
        }
    }
    @Published var quality: VideoQuality { didSet { defaults.set(quality.rawValue, forKey: "quality") } }
    @Published var countdownEnabled: Bool { didSet { defaults.set(countdownEnabled, forKey: "countdownEnabled") } }
    @Published var makeLinkPublic: Bool { didSet { defaults.set(makeLinkPublic, forKey: "makeLinkPublic") } }
    /// Where finished videos go. nil until the user chooses on the welcome screen.
    @Published var saveDestination: SaveDestination? {
        didSet { defaults.set(saveDestination?.rawValue, forKey: "saveDestination") }
    }
    @Published var showWelcomeOnLaunch: Bool { didSet { defaults.set(showWelcomeOnLaunch, forKey: "showWelcomeOnLaunch") } }

    var destination: SaveDestination { saveDestination ?? .local }

    // MARK: Components
    private let recorder = Recorder()
    let bubble = CameraBubbleController()
    private let controlBar = ControlBarController()
    private let countdown = CountdownController()
    private var timer: Timer?
    private var activeSince: Date?
    private var accumulated: TimeInterval = 0
    private var startTask: Task<Void, Never>?
    private var recordingScreen: NSScreen?

    var isRecording: Bool { phase == .recording || phase == .paused }

    private init() {
        scene = RecordingScene(rawValue: defaults.string(forKey: "scene") ?? "") ?? .screenAndCamera
        cameraID = defaults.string(forKey: "cameraID")
        microphoneEnabled = defaults.object(forKey: "microphoneEnabled") as? Bool ?? true
        microphoneID = defaults.string(forKey: "microphoneID")
        systemAudioEnabled = defaults.object(forKey: "systemAudioEnabled") as? Bool ?? true
        if let raw = defaults.object(forKey: "displayID") as? Int { displayID = CGDirectDisplayID(raw) } else { displayID = nil }
        bubbleSize = BubbleSize(rawValue: defaults.string(forKey: "bubbleSize") ?? "") ?? .medium
        quality = VideoQuality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .hd1080
        countdownEnabled = defaults.object(forKey: "countdownEnabled") as? Bool ?? true
        makeLinkPublic = defaults.object(forKey: "makeLinkPublic") as? Bool ?? true
        saveDestination = SaveDestination(rawValue: defaults.string(forKey: "saveDestination") ?? "")
        showWelcomeOnLaunch = defaults.object(forKey: "showWelcomeOnLaunch") as? Bool ?? false

        loadRecent()
        refreshDevices()

        bubble.onSizeChange = { [weak self] size in self?.bubbleSize = size }
        bubble.onHideRequest = { [weak self] in
            guard let self else { return }
            if self.isRecording {
                self.bubble.hide()
                self.bubbleVisible = false
            } else {
                self.hideBubble()
            }
        }
        recorder.onUnexpectedStop = {
            Task { @MainActor in AppState.shared.stop() }
        }

        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification, NSApplication.didChangeScreenParametersNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AppState.shared.refreshDevices() }
            }
        }
    }

    // MARK: - Devices

    func refreshDevices() {
        cameras = Devices.cameras()
        microphones = Devices.microphones()
        displays = Devices.displays()
        if let id = cameraID, !cameras.contains(where: { $0.id == id }) { cameraID = nil }
        if let id = microphoneID, !microphones.contains(where: { $0.id == id }) { microphoneID = nil }
        if let id = displayID, !displays.contains(where: { $0.id == id }) { displayID = nil }
    }

    // MARK: - Camera bubble preview

    func showBubble() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                Alerts.show("Sin acceso a la cámara", "Activa la cámara para Loomaion en Ajustes del Sistema → Privacidad y seguridad → Cámara.")
                return
            }
            bubble.show(cameraID: cameraID, size: bubbleSize, on: NSScreen.screen(for: displayID))
            bubbleVisible = true
        }
    }

    func hideBubble() {
        bubble.hide()
        bubbleVisible = false
    }

    func toggleBubble() {
        bubbleVisible ? hideBubble() : showBubble()
    }

    // MARK: - Recording flow

    func toggleRecording() {
        switch phase {
        case .idle: start()
        case .countdown: cancelCountdown()
        case .recording, .paused: stop()
        case .finishing: break
        }
    }

    func start() {
        guard phase == .idle else { return }
        startTask = Task { await runStart() }
    }

    private func runStart() async {
        // Permissions
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            if !CGPreflightScreenCaptureAccess() {
                Alerts.screenPermission()
                return
            }
        }
        var micEnabled = microphoneEnabled
        if micEnabled, !(await AVCaptureDevice.requestAccess(for: .audio)) {
            micEnabled = false
            Alerts.show("Sin acceso al micrófono", "Se grabará sin tu voz. Puedes activarlo en Ajustes del Sistema → Privacidad y seguridad → Micrófono.")
        }

        let screen = NSScreen.screen(for: displayID)
        recordingScreen = screen

        if scene.usesCamera {
            if await AVCaptureDevice.requestAccess(for: .video) {
                bubble.show(cameraID: cameraID, size: bubbleSize, on: screen)
                bubbleVisible = true
            } else {
                Alerts.show("Sin acceso a la cámara", "Se grabará sin cámara. Puedes activarla en Ajustes del Sistema → Privacidad y seguridad → Cámara.")
            }
        }

        // Countdown (Loomaion windows are never recorded, so this is safe to show).
        if countdownEnabled {
            for n in [3, 2, 1] {
                phase = .countdown(n)
                countdown.show(n, on: screen)
                do { try await Task.sleep(for: .seconds(1)) } catch {
                    countdown.hide()
                    abortStart()
                    return
                }
            }
            countdown.hide()
        } else {
            phase = .countdown(0)
            try? await Task.sleep(for: .milliseconds(300))
        }
        if Task.isCancelled { abortStart(); return }

        let config = RecorderConfig(
            displayID: screen?.displayID,
            quality: quality,
            systemAudio: systemAudioEnabled,
            microphone: micEnabled,
            microphoneID: microphoneID,
            keepWindowID: bubble.windowID
        )
        do {
            try await recorder.start(config, output: Paths.newRawURL())
            phase = .recording
            accumulated = 0
            elapsed = 0
            activeSince = Date()
            startTimer()
            controlBar.show(on: screen, state: self)
            NSSound(named: "Tink")?.play()
        } catch {
            abortStart()
            Alerts.show("No se pudo empezar a grabar", error.localizedDescription)
        }
    }

    private func abortStart() {
        phase = .idle
        if bubbleVisible { hideBubble() }
    }

    func cancelCountdown() {
        startTask?.cancel()
    }

    func togglePause() {
        switch phase {
        case .recording:
            recorder.pause()
            if let since = activeSince { accumulated += Date().timeIntervalSince(since) }
            activeSince = nil
            phase = .paused
        case .paused:
            recorder.resume()
            activeSince = Date()
            phase = .recording
        default:
            break
        }
    }

    func stop() {
        guard isRecording else { return }
        phase = .finishing
        stopTimer()
        controlBar.hide()
        hideBubble()
        Task {
            do {
                let url = try await recorder.stop()
                phase = .idle
                NSSound(named: "Pop")?.play()
                EditorWindow.open(rawURL: url, title: Paths.defaultTitle())
            } catch {
                phase = .idle
                Alerts.show("No se pudo guardar la grabación", error.localizedDescription)
            }
        }
    }

    func cancelRecording() {
        guard isRecording else { return }
        let wasRecording = phase == .recording
        if wasRecording { togglePause() }
        guard Alerts.confirm("¿Borrar esta grabación?", "Se descartará todo lo grabado hasta ahora.", confirm: "Borrar", destructive: true) else {
            if wasRecording { togglePause() }
            return
        }
        phase = .finishing
        stopTimer()
        controlBar.hide()
        hideBubble()
        Task {
            await recorder.cancel()
            phase = .idle
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { AppState.shared.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
        activeSince = nil
    }

    private func tick() {
        var total = accumulated
        if let since = activeSince { total += Date().timeIntervalSince(since) }
        elapsed = total
    }

    // MARK: - Quit

    /// Quits for real: stops the camera and any recording, then makes sure the process exits.
    func quit() {
        if isRecording {
            guard Alerts.confirm("Hay una grabación en curso", "Si sales ahora se perderá.", confirm: "Salir", destructive: true) else { return }
        }
        GoogleAuth.shared.cancelSignIn()
        bubble.hide()
        controlBar.hide()
        countdown.hide()
        Task {
            if isRecording { await recorder.cancel() }
            NSApp.terminate(nil)
        }
        // Safety net: never stay alive in the background after "Salir".
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { exit(0) }
    }

    // MARK: - Recent recordings

    private func loadRecent() {
        guard let data = defaults.data(forKey: "recent"),
              let items = try? JSONDecoder().decode([RecentRecording].self, from: data) else { return }
        recent = items
    }

    func addRecent(_ item: RecentRecording) {
        recent.removeAll { $0.id == item.id }
        recent.insert(item, at: 0)
        if recent.count > 10 { recent = Array(recent.prefix(10)) }
        if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: "recent") }
    }
}
