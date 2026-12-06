import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var auth: GoogleAuth

    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var connecting = false
    @State private var authError: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var showGuide = false

    var body: some View {
        Form {
            Section {
                googleSection
            } header: {
                Label("Google Drive", systemImage: "icloud")
            }

            Section {
                Picker("Calidad", selection: $state.quality) {
                    ForEach(VideoQuality.allCases) { q in Text(q.title).tag(q) }
                }
                Toggle("Cuenta atrás de 3 segundos antes de grabar", isOn: $state.countdownEnabled)
                Picker("Tamaño de la burbuja de cámara", selection: $state.bubbleSize) {
                    ForEach(BubbleSize.allCases) { s in Text(s.title).tag(s) }
                }
                LabeledContent("Carpeta de vídeos") {
                    HStack {
                        Text(Paths.recordingsFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .foregroundStyle(.secondary)
                        Button("Abrir") { NSWorkspace.shared.open(Paths.recordingsFolder) }
                    }
                }
            } header: {
                Label("Grabación", systemImage: "record.circle")
            }

            Section {
                Picker("Guardar los vídeos en", selection: Binding(
                    get: { state.destination },
                    set: { state.saveDestination = $0 }
                )) {
                    ForEach(SaveDestination.allCases) { d in Text(d.title).tag(d) }
                }
                Toggle("Preguntar dónde guardar cada vez que abra la app", isOn: $state.showWelcomeOnLaunch)
                Toggle("Abrir Loomaion al iniciar sesión", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                LabeledContent("Empezar / terminar grabación") { Text("⌥ ⌘ R").font(.system(.body, design: .monospaced)) }
                LabeledContent("Pausar / reanudar") { Text("⌥ ⌘ P").font(.system(.body, design: .monospaced)) }
            } header: {
                Label("General", systemImage: "gearshape")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            clientID = auth.clientID
            clientSecret = auth.clientSecret
            showGuide = false
        }
    }

    @ViewBuilder
    private var googleSection: some View {
        if auth.isSignedIn {
            LabeledContent("Cuenta") {
                HStack {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(auth.email ?? "Conectada")
                }
            }
            Toggle("Cualquiera con el enlace puede ver el vídeo", isOn: $state.makeLinkPublic)
            Text("Los vídeos se suben a la carpeta «\(DriveUploader.folderName)» de tu Drive y el enlace se copia automáticamente.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Desconectar cuenta", role: .destructive) { auth.signOut() }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if auth.isConfigured {
                    Label("Credenciales de Google cargadas", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    Text("Pulsa «Conectar con Google» e inicia sesión en el navegador.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Pulsa «Conectar con Google». Loomaion buscará en tu carpeta Descargas el archivo client_secret_….json que bajaste de Google Cloud. Si no lo encuentra, te pedirá que lo elijas.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let authError {
                Text(authError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }

            HStack {
                if connecting {
                    ProgressView().controlSize(.small)
                    Text("Termina el inicio de sesión en el navegador…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Elegir archivo JSON…") {
                    if let url = auth.pickClientJSON() {
                        do {
                            try auth.importClientJSON(from: url)
                            clientID = auth.clientID
                            clientSecret = auth.clientSecret
                            connect(useFields: false)
                        } catch {
                            authError = error.localizedDescription
                        }
                    }
                }
                .disabled(connecting)
                if connecting {
                    Button("Cancelar") { auth.cancelSignIn() }
                } else {
                    Button("Conectar con Google") {
                        connect(useFields: false)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            DisclosureGroup("Introducir el ID y el secreto a mano") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("ID de cliente", text: $clientID, prompt: Text("123…apps.googleusercontent.com"))
                    SecureField("Secreto de cliente", text: $clientSecret, prompt: Text("GOCSPX-…"))
                    HStack {
                        Spacer()
                        Button("Guardar y conectar") { connect(useFields: true) }
                            .disabled(connecting || clientID.trimmingCharacters(in: .whitespaces).isEmpty || clientSecret.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.vertical, 4)
            }

            DisclosureGroup("¿Te sale un error de Google al iniciar sesión?", isExpanded: $showGuide) {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "«Acceso bloqueado» o «no ha completado el proceso de verificación»: en la pantalla de consentimiento, pestaña «Público», pulsa «Publicar app» (o añade tu email como usuario de prueba).",
                         link: ("Abrir «Público» en Google Cloud", "https://console.cloud.google.com/auth/audience"))
                    step(2, "«Google no ha verificado esta aplicación»: pulsa «Configuración avanzada» → «Ir a Loomaion». Es tu propia app.", link: nil)
                    step(3, "Error al subir sobre la API de Drive: activa la Google Drive API en tu proyecto.",
                         link: ("Activar Google Drive API", "https://console.cloud.google.com/apis/library/drive.googleapis.com"))
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func step(_ n: Int, _ text: String, link: (String, String)?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
            VStack(alignment: .leading, spacing: 4) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                if let link, let url = URL(string: link.1) {
                    Link(link.0, destination: url).font(.callout)
                }
            }
        }
    }

    private func connect(useFields: Bool) {
        authError = nil
        if useFields {
            auth.saveCredentials(clientID: clientID, clientSecret: clientSecret)
        }
        connecting = true
        Task {
            do {
                try await auth.connect()
            } catch {
                authError = error.localizedDescription
            }
            clientID = auth.clientID
            clientSecret = auth.clientSecret
            connecting = false
        }
    }
}
