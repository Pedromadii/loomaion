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
            showGuide = !auth.isSignedIn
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
            DisclosureGroup("Cómo conseguir el ID y el secreto (una sola vez, unos 10 minutos)", isExpanded: $showGuide) {
                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Entra en Google Cloud Console con tu cuenta de Google y crea un proyecto nuevo llamado «Loomaion».",
                         link: ("Abrir Google Cloud Console", "https://console.cloud.google.com/projectcreate"))
                    step(2, "Activa la API de Google Drive para ese proyecto (botón «Habilitar»).",
                         link: ("Activar Google Drive API", "https://console.cloud.google.com/apis/library/drive.googleapis.com"))
                    step(3, "Configura la pantalla de consentimiento: tipo «Externo», nombre «Loomaion» y tu email. Luego, en «Público» (Audience), pulsa «Publicar app» para que la sesión no caduque cada 7 días.",
                         link: ("Abrir pantalla de consentimiento", "https://console.cloud.google.com/auth/branding"))
                    step(4, "Crea un cliente OAuth de tipo «App de escritorio» (Desktop app) y copia el ID de cliente y el secreto.",
                         link: ("Crear cliente OAuth", "https://console.cloud.google.com/auth/clients/create"))
                    step(5, "Pégalos aquí abajo y pulsa «Conectar con Google». Si Google avisa de que la app no está verificada, pulsa «Configuración avanzada» → «Ir a Loomaion»: es tu propia app.", link: nil)
                }
                .padding(.vertical, 6)
            }

            TextField("ID de cliente", text: $clientID, prompt: Text("123…apps.googleusercontent.com"))
            SecureField("Secreto de cliente", text: $clientSecret, prompt: Text("GOCSPX-…"))

            if let authError {
                Text(authError).font(.caption).foregroundStyle(.red)
            }

            HStack {
                if connecting {
                    ProgressView().controlSize(.small)
                    Text("Termina el proceso en el navegador…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Conectar con Google") {
                    connect()
                }
                .buttonStyle(.borderedProminent)
                .disabled(connecting || clientID.trimmingCharacters(in: .whitespaces).isEmpty || clientSecret.trimmingCharacters(in: .whitespaces).isEmpty)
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

    private func connect() {
        authError = nil
        auth.saveCredentials(clientID: clientID, clientSecret: clientSecret)
        connecting = true
        Task {
            do {
                try await auth.signIn()
            } catch {
                authError = error.localizedDescription
            }
            connecting = false
        }
    }
}
