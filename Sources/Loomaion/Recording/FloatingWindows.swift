import AppKit
import AVFoundation
import SwiftUI

// MARK: - Shared helpers

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
func makeFloatingPanel(size: NSSize) -> NSPanel {
    let panel = NSPanel(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isMovableByWindowBackground = true
    return panel
}

// MARK: - Camera bubble

final class BubbleView: NSView {
    let previewLayer: AVCaptureVideoPreviewLayer
    var menuProvider: (() -> NSMenu?)?

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        layer?.borderWidth = 3
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        layer?.cornerRadius = bounds.width / 2
        CATransaction.commit()
    }

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

/// The round, draggable, always-on-top camera window. Because it is a real window on screen,
/// ScreenCaptureKit records it together with the screen — exactly how Loom does it.
@MainActor
final class CameraBubbleController: NSObject {
    private var panel: NSPanel?
    private var view: BubbleView?
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "loomaion.camera")
    private var configuredCameraID: String?? = .none
    private var size: BubbleSize = .medium

    var onSizeChange: ((BubbleSize) -> Void)?
    var onHideRequest: (() -> Void)?

    var windowID: CGWindowID? {
        guard let panel, panel.isVisible else { return nil }
        return CGWindowID(panel.windowNumber)
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(cameraID: String?, size: BubbleSize, on screen: NSScreen?) {
        configure(cameraID: cameraID)
        let panel = self.panel ?? makePanel()
        let wasVisible = panel.isVisible
        apply(size: size)
        if !wasVisible {
            let frame = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
            panel.setFrameOrigin(NSPoint(x: frame.minX + 32, y: frame.minY + 32))
        }
        panel.orderFrontRegardless()
        let session = self.session
        sessionQueue.async {
            if !session.isRunning { session.startRunning() }
        }
    }

    func hide() {
        panel?.orderOut(nil)
        let session = self.session
        sessionQueue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    func apply(size: BubbleSize) {
        self.size = size
        guard let panel else { return }
        let d = size.diameter
        let old = panel.frame
        let newFrame = NSRect(x: old.minX, y: old.minY, width: d, height: d)
        panel.setFrame(newFrame, display: true)
    }

    private func makePanel() -> NSPanel {
        let panel = makeFloatingPanel(size: NSSize(width: size.diameter, height: size.diameter))
        let view = BubbleView(session: session)
        view.menuProvider = { [weak self] in self?.contextMenu() }
        panel.contentView = view
        self.panel = panel
        self.view = view
        return panel
    }

    private func configure(cameraID: String?) {
        if case .some(let current) = configuredCameraID, current == cameraID { return }
        configuredCameraID = .some(cameraID)
        let session = self.session
        sessionQueue.async {
            session.beginConfiguration()
            session.sessionPreset = .high
            for input in session.inputs { session.removeInput(input) }
            let device = cameraID.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
            if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.applyMirroring() } }
        }
        applyMirroring()
    }

    private func applyMirroring() {
        guard let connection = view?.previewLayer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = true
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        for option in BubbleSize.allCases {
            let item = NSMenuItem(title: "Tamaño: \(option.title)", action: #selector(sizeItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = option == size ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let hide = NSMenuItem(title: "Ocultar cámara", action: #selector(hideItem), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        return menu
    }

    @objc private func sizeItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let size = BubbleSize(rawValue: raw) else { return }
        apply(size: size)
        onSizeChange?(size)
    }

    @objc private func hideItem() {
        onHideRequest?()
    }
}

// MARK: - Recording control bar (not recorded: Loomaion's own windows are excluded)

struct RecordingControlsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.phase == .paused ? Color.orange : Color.red)
                    .frame(width: 10, height: 10)
                Text(formatTime(state.elapsed))
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
            }
            Divider().frame(height: 18).overlay(Color.white.opacity(0.3))
            Button {
                state.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.red))
            }
            .buttonStyle(.plain)
            .help("Terminar grabación (⌥⌘R)")

            Button {
                state.togglePause()
            } label: {
                Image(systemName: state.phase == .paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .help(state.phase == .paused ? "Reanudar (⌥⌘P)" : "Pausar (⌥⌘P)")

            Button {
                state.cancelRecording()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .help("Cancelar y borrar")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().stroke(Color.white.opacity(0.15)))
        .padding(4)
    }
}

@MainActor
final class ControlBarController {
    private var panel: NSPanel?

    func show(on screen: NSScreen?, state: AppState) {
        let hosting = FirstMouseHostingView(rootView: RecordingControlsView(state: state))
        let size = hosting.fittingSize
        let panel = self.panel ?? makeFloatingPanel(size: size)
        panel.contentView = hosting
        panel.setContentSize(size)
        let frame = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: frame.midX - size.width / 2, y: frame.minY + 24))
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

// MARK: - Countdown

final class CountdownModel: ObservableObject {
    @Published var value = 3
}

struct CountdownView: View {
    @ObservedObject var model: CountdownModel

    var body: some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.75))
            Text("\(model.value)")
                .font(.system(size: 96, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .contentTransition(.numericText())
        }
        .frame(width: 180, height: 180)
    }
}

@MainActor
final class CountdownController {
    private var panel: NSPanel?
    private let model = CountdownModel()

    func show(_ value: Int, on screen: NSScreen?) {
        withAnimation { model.value = value }
        if panel == nil {
            let panel = makeFloatingPanel(size: NSSize(width: 180, height: 180))
            panel.ignoresMouseEvents = true
            panel.contentView = NSHostingView(rootView: CountdownView(model: model))
            self.panel = panel
        }
        guard let panel else { return }
        let frame = (screen ?? NSScreen.main)?.frame ?? .zero
        panel.setFrameOrigin(NSPoint(x: frame.midX - 90, y: frame.midY - 90))
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}
