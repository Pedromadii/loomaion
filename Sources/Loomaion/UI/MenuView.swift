import AppKit
import SwiftUI

struct MenuBarLabel: View {
    @ObservedObject var state: AppState

    var body: some View {
        switch state.phase {
        case .idle:
            Image(systemName: "record.circle")
        case .countdown(let n):
            Image(systemName: n > 0 ? "\(n).circle.fill" : "record.circle")
        case .recording:
            HStack(spacing: 4) {
                Image(systemName: "record.circle.fill")
                Text(formatTime(state.elapsed)).monospacedDigit()
            }
        case .paused:
            HStack(spacing: 4) {
                Image(systemName: "pause.circle.fill")
                Text(formatTime(state.elapsed)).monospacedDigit()
            }
        case .finishing:
            Image(systemName: "hourglass")
        }
    }
}

struct MenuView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var auth = GoogleAuth.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch state.phase {
            case .idle:
                setup
                startButton
            case .countdown(let n):
                countdownView(n)
            case .recording, .paused:
                recordingView
            case .finishing:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Guardando la grabación…")
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 20)
            }
            if !state.recent.isEmpty && state.phase == .idle {
                Divider()
                recentList
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 320)
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Image(systemName: "record.circle.fill").foregroundStyle(.red)
            Text("Loomaion").font(.headline)
            Spacer()
            if state.destination == .drive && !auth.isSignedIn {
                Button {
                    openSettings()
                } label: {
                    Label("Conectar Drive", systemImage: "exclamationmark.icloud")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.orange)
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Scene selector
            Text("Escena").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(RecordingScene.allCases) { scene in
                    Button {
                        state.scene = scene
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: scene.icon).font(.system(size: 22))
                            Text(scene.title).font(.caption)
                        }
                        .frame(maxWidth: .infinity, minHeight: 62)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(state.scene == scene ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(state.scene == scene ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if state.displays.count > 1 {
                row("display", "Pantalla") {
                    Picker("", selection: $state.displayID) {
                        Text("Principal").tag(CGDirectDisplayID?.none)
                        ForEach(state.displays) { d in
                            Text(d.name).tag(CGDirectDisplayID?.some(d.id))
                        }
                    }
                    .labelsHidden()
                }
            }

            if state.scene.usesCamera {
                row("camera", "Cámara") {
                    Picker("", selection: $state.cameraID) {
                        Text("Predeterminada").tag(String?.none)
                        ForEach(state.cameras) { c in
                            Text(c.name).tag(String?.some(c.id))
                        }
                    }
                    .labelsHidden()
                }
                HStack {
                    Picker("Burbuja", selection: $state.bubbleSize) {
                        ForEach(BubbleSize.allCases) { s in Text(s.title).tag(s) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Button(state.bubbleVisible ? "Ocultar" : "Ver cámara") {
                        state.toggleBubble()
                    }
                    .controlSize(.small)
                }
            }

            row("mic", "Micrófono") {
                HStack(spacing: 6) {
                    Toggle("", isOn: $state.microphoneEnabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    Picker("", selection: $state.microphoneID) {
                        Text("Predeterminado").tag(String?.none)
                        ForEach(state.microphones) { m in
                            Text(m.name).tag(String?.some(m.id))
                        }
                    }
                    .labelsHidden()
                    .disabled(!state.microphoneEnabled)
                }
            }

            row("tray.and.arrow.down", "Guardar en") {
                Picker("", selection: Binding(
                    get: { state.destination },
                    set: { state.saveDestination = $0 }
                )) {
                    ForEach(SaveDestination.allCases) { d in Text(d.title).tag(d) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            row("speaker.wave.2", "Sonido del Mac") {
                Toggle("", isOn: $state.systemAudioEnabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var startButton: some View {
        VStack(spacing: 6) {
            Button {
                closeMenu()
                state.start()
            } label: {
                HStack {
                    Image(systemName: "record.circle")
                    Text("Empezar grabación").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            Text("Atajo: ⌥⌘R para empezar / terminar · ⌥⌘P pausa")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func countdownView(_ n: Int) -> some View {
        VStack(spacing: 10) {
            Text(n > 0 ? "Empezando en \(n)…" : "Empezando…").font(.title3.weight(.semibold))
            Button("Cancelar") { state.cancelCountdown() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var recordingView: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(state.phase == .paused ? Color.orange : Color.red).frame(width: 10, height: 10)
                Text(state.phase == .paused ? "En pausa" : "Grabando")
                Spacer()
                Text(formatTime(state.elapsed)).font(.system(.title2, design: .monospaced))
            }
            HStack(spacing: 8) {
                Button {
                    closeMenu()
                    state.stop()
                } label: {
                    Label("Terminar", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                Button {
                    state.togglePause()
                } label: {
                    Label(state.phase == .paused ? "Reanudar" : "Pausar",
                          systemImage: state.phase == .paused ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                Button {
                    closeMenu()
                    state.cancelRecording()
                } label: {
                    Image(systemName: "trash")
                }
                .help("Cancelar y borrar")
            }
            .controlSize(.large)
        }
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recientes").font(.caption).foregroundStyle(.secondary)
            ForEach(state.recent.prefix(4)) { item in
                HStack(spacing: 8) {
                    Image(systemName: item.link != nil ? "icloud.fill" : "film")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                    Text(item.title).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    if let link = item.link {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link, forType: .string)
                        } label: {
                            Image(systemName: "link")
                        }
                        .buttonStyle(.borderless)
                        .help("Copiar enlace")
                        Button {
                            if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                        }
                        .buttonStyle(.borderless)
                        .help("Abrir en Drive")
                    } else {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.filePath)])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("Mostrar en Finder")
                    }
                }
                .font(.callout)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button {
                NSWorkspace.shared.open(Paths.recordingsFolder)
                closeMenu()
            } label: {
                Label("Mis vídeos", systemImage: "folder")
            }
            Spacer()
            Button {
                openSettings()
            } label: {
                Label("Ajustes", systemImage: "gearshape")
            }
            Button {
                closeMenu()
                state.quit()
            } label: {
                Label("Salir", systemImage: "power")
            }
            .help("Cerrar Loomaion por completo")
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .font(.callout)
    }

    // MARK: Helpers

    private func row<Content: View>(_ icon: String, _ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
            Text(title).frame(width: 92, alignment: .leading)
            content()
        }
    }

    private func openSettings() {
        closeMenu()
        WindowManager.shared.showSettings()
    }

    private func closeMenu() {
        dismiss()
        for window in NSApp.windows where window.className.contains("MenuBarExtra") && window.isVisible {
            window.orderOut(nil)
        }
    }
}
