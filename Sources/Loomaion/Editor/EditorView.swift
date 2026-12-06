import AVKit
import SwiftUI

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}

struct TimelineBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let d = max(model.duration, 0.001)
            let x: (Double) -> CGFloat = { CGFloat($0 / d) * width }

            ZStack(alignment: .leading) {
                // Thumbnails
                HStack(spacing: 0) {
                    if model.thumbnails.isEmpty {
                        Rectangle().fill(Color.gray.opacity(0.25))
                    } else {
                        ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, img in
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: width / CGFloat(model.thumbnails.count), height: height)
                                .clipped()
                        }
                    }
                }

                // Removed parts
                ForEach(Array(model.removed.enumerated()), id: \.offset) { _, r in
                    ZStack {
                        Rectangle().fill(Color.black.opacity(0.7))
                        Rectangle().fill(Color.red.opacity(0.25))
                        Image(systemName: "scissors")
                            .foregroundStyle(.white.opacity(0.8))
                            .opacity(x(r.upperBound) - x(r.lowerBound) > 24 ? 1 : 0)
                    }
                    .frame(width: max(1, x(r.upperBound) - x(r.lowerBound)), height: height)
                    .offset(x: x(r.lowerBound))
                }

                // Selection
                if let sel = model.selection {
                    Rectangle()
                        .fill(Color.yellow.opacity(0.3))
                        .overlay(Rectangle().stroke(Color.yellow, lineWidth: 2))
                        .frame(width: max(2, x(sel.upperBound) - x(sel.lowerBound)), height: height)
                        .offset(x: x(sel.lowerBound))
                } else if let a = model.markIn {
                    Rectangle().fill(Color.yellow).frame(width: 2, height: height).offset(x: x(a) - 1)
                }

                // Playhead
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 3, height: height + 8)
                    .shadow(radius: 2)
                    .offset(x: x(model.currentTime) - 1.5)
            }
            .frame(width: width, height: height, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    let fraction = min(max(0, value.location.x / width), 1)
                    model.seek(to: Double(fraction) * model.duration)
                }
            )
        }
    }
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            PlayerView(player: model.player)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .frame(minHeight: 300)

            HStack(spacing: 12) {
                Button(action: model.togglePlay) {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 22)
                }
                .controlSize(.large)
                Text("\(formatTime(model.currentTime)) / \(formatTime(model.duration))")
                    .font(.system(.body, design: .monospaced))
                Spacer()
                if model.hasEdits {
                    Text("Duración final: \(formatTime(model.keptDuration))")
                        .foregroundStyle(.secondary)
                }
            }

            TimelineBar(model: model)
                .frame(height: 64)
                .disabled(model.isBusy || model.isFinished)

            editTools
                .disabled(model.isBusy || model.isFinished)

            Divider()

            bottomBar
        }
        .padding(18)
        .frame(minWidth: 860, minHeight: 600)
    }

    private var editTools: some View {
        HStack(spacing: 8) {
            Button {
                model.trimStartHere()
            } label: {
                Label("Recortar inicio hasta aquí", systemImage: "arrow.left.to.line")
            }
            .help("Elimina todo lo anterior a la posición actual")

            Divider().frame(height: 18)

            Button {
                model.setMarkIn()
            } label: {
                Label("Inicio del corte", systemImage: "chevron.left.to.line")
            }
            .help("Marca dónde empieza el trozo que quieres quitar")

            Button {
                model.setMarkOut()
            } label: {
                Label("Fin del corte", systemImage: "chevron.right.to.line")
            }
            .help("Marca dónde termina el trozo que quieres quitar")

            Button(role: .destructive) {
                model.deleteSelection()
            } label: {
                Label("Quitar trozo", systemImage: "scissors")
            }
            .disabled(model.selection == nil)
            .help("Elimina el trozo marcado en amarillo")

            Divider().frame(height: 18)

            Button {
                model.trimEndHere()
            } label: {
                Label("Recortar final desde aquí", systemImage: "arrow.right.to.line")
            }
            .help("Elimina todo lo posterior a la posición actual")

            Spacer()

            Button {
                model.undo()
            } label: {
                Label("Deshacer", systemImage: "arrow.uturn.backward")
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!model.hasEdits)
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var bottomBar: some View {
        switch model.status {
        case .editing:
            HStack(spacing: 10) {
                TextField("Título del vídeo", text: $model.title)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 340)
                Spacer()
                Button("Descartar", role: .destructive) { onClose() }
                if AppState.shared.destination == .drive {
                    Button("Guardar solo en el Mac") { Task { await model.saveLocally() } }
                    Button {
                        Task { await model.upload() }
                    } label: {
                        Label("Subir a Google Drive", systemImage: "icloud.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                } else {
                    Button {
                        Task { await model.upload() }
                    } label: {
                        Label("Subir a Drive", systemImage: "icloud.and.arrow.up")
                    }
                    Button {
                        Task { await model.saveLocally() }
                    } label: {
                        Label("Guardar en el Mac", systemImage: "internaldrive")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }

        case .exporting(let p):
            progressRow("Preparando el vídeo…", p)

        case .uploading(let p):
            progressRow("Subiendo a Google Drive…", p)

        case .saved(let url):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                VStack(alignment: .leading) {
                    Text("Vídeo guardado").font(.headline)
                    Text(url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button {
                    Task { await model.upload() }
                } label: {
                    Label("Subir a Google Drive", systemImage: "icloud.and.arrow.up")
                }
                Button("Cerrar") { onClose() }.buttonStyle(.borderedProminent)
            }

        case .uploaded(let link, let file):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
                VStack(alignment: .leading, spacing: 2) {
                    Text("¡Subido! Enlace copiado al portapapeles").font(.headline)
                    Text(link).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                Button("Copiar enlace") { model.copyToClipboard(link) }
                Button("Abrir en Drive") {
                    if let url = URL(string: link) { NSWorkspace.shared.open(url) }
                }
                Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                Button("Cerrar") { onClose() }.buttonStyle(.borderedProminent)
            }

        case .failed(let message):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title2)
                Text(message).lineLimit(3)
                Spacer()
                Button("Volver") { model.backToEditing() }
                Button("Reintentar subida") { Task { await model.upload() } }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func progressRow(_ text: String, _ value: Double) -> some View {
        HStack(spacing: 12) {
            Text(text)
            ProgressView(value: min(max(value, 0), 1))
            Text("\(Int(min(max(value, 0), 1) * 100)) %")
                .font(.system(.body, design: .monospaced))
                .frame(width: 52, alignment: .trailing)
        }
    }
}
