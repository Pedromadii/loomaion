import AppKit
import SwiftUI

/// Shown at launch: choose where finished videos are saved — the Mac or Google Drive.
struct WelcomeView: View {
    @ObservedObject var state: AppState
    @ObservedObject var auth: GoogleAuth
    var onDone: () -> Void

    @State private var connecting = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.red)
                Text("¿Dónde quieres guardar tus vídeos?")
                    .font(.title2.bold())
                Text("Podrás cambiarlo en cualquier momento desde el icono ⏺ de la barra de menús.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 16) {
                card(
                    icon: "internaldrive",
                    title: "Guardar en mi Mac",
                    text: "Los vídeos se guardan en Películas › Loomaion. No hace falta configurar nada.",
                    selected: state.saveDestination == .local
                ) {
                    Button("Usar mi Mac") {
                        state.saveDestination = .local
                        onDone()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(connecting)
                }

                card(
                    icon: "icloud.and.arrow.up",
                    title: "Guardar en Google Drive",
                    text: auth.isSignedIn
                        ? "Conectado como \(auth.email ?? "tu cuenta"). Los vídeos se suben y el enlace se copia solo."
                        : "Se suben a la carpeta «Loomaion» de tu Drive y el enlace se copia solo. Ten en Descargas tu archivo client_secret_….json.",
                    selected: state.saveDestination == .drive
                ) {
                    if auth.isSignedIn {
                        Button("Usar Google Drive") {
                            state.saveDestination = .drive
                            onDone()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else if connecting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Inicia sesión en el navegador…").font(.caption)
                            Button("Cancelar") { auth.cancelSignIn() }.controlSize(.small)
                        }
                    } else {
                        Button("Conectar Google Drive") { connect() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    }
                }
            }

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Preguntarme esto cada vez que abra Loomaion", isOn: $state.showWelcomeOnLaunch)
                .font(.callout)
        }
        .padding(28)
        .frame(width: 640)
    }

    private func card<Actions: View>(
        icon: String,
        title: String,
        text: String,
        selected: Bool,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(Color.accentColor)
                .frame(height: 40)
            Text(title).font(.headline)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            actions()
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 230)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2 : 1)
        )
    }

    private func connect() {
        error = nil
        connecting = true
        Task {
            do {
                if try await auth.connect() {
                    state.saveDestination = .drive
                    connecting = false
                    onDone()
                    return
                }
            } catch {
                self.error = error.localizedDescription
            }
            connecting = false
        }
    }
}
