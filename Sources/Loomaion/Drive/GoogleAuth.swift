import AppKit
import CryptoKit
import Foundation
import Network
import Security
import UniformTypeIdentifiers

enum AuthError: LocalizedError {
    case notConfigured
    case notSignedIn
    case denied(String)
    case stateMismatch
    case cancelled
    case expired
    case server(String)
    case badJSON

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Falta configurar el ID y el secreto de cliente de Google en Ajustes."
        case .notSignedIn: return "No has conectado tu cuenta de Google. Hazlo en Ajustes."
        case .denied(let e): return "Google rechazó el acceso (\(e))."
        case .stateMismatch: return "La respuesta de Google no era válida. Inténtalo de nuevo."
        case .cancelled: return "Se canceló la conexión con Google (o tardó demasiado)."
        case .expired: return "La sesión de Google caducó. Vuelve a conectar tu cuenta en Ajustes."
        case .server(let body): return "Error de Google: \(body)"
        case .badJSON: return "Ese archivo no es un JSON de credenciales de Google (client_secret_….json)."
        }
    }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "com.loomaion.app"

    private static func base(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }

    static func set(_ value: String?, for key: String) {
        SecItemDelete(base(key) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var item = base(key)
        item[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        var query = base(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Local redirect server (OAuth for desktop apps uses http://127.0.0.1:<port>)

final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loomaion.oauth")
    private let expectedState: String
    private var startContinuation: CheckedContinuation<UInt16, Error>?
    private var codeContinuation: CheckedContinuation<String, Error>?
    private var pendingResult: Result<String, Error>?
    private var finished = false

    init(expectedState: String) throws {
        self.expectedState = expectedState
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            queue.async {
                self.startContinuation = cont
                self.listener.stateUpdateHandler = { [weak self] state in
                    self?.handleListenerState(state)
                }
                self.listener.newConnectionHandler = { [weak self] connection in
                    self?.handle(connection)
                }
                self.listener.start(queue: self.queue)
            }
        }
    }

    func waitForCode() async throws -> String {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            queue.async {
                if let result = self.pendingResult {
                    self.pendingResult = nil
                    cont.resume(with: result)
                } else {
                    self.codeContinuation = cont
                }
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failure(AuthError.cancelled)) }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            let port = listener.port?.rawValue ?? 0
            startContinuation?.resume(returning: port)
            startContinuation = nil
        case .failed(let error):
            startContinuation?.resume(throwing: error)
            startContinuation = nil
            finish(.failure(error))
        default:
            break
        }
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, let comps = URLComponents(string: "http://127.0.0.1" + String(parts[1])) else {
                self.respond(connection, status: "400 Bad Request", body: "")
                return
            }
            let items = comps.queryItems ?? []
            let error = items.first { $0.name == "error" }?.value
            let code = items.first { $0.name == "code" }?.value
            let state = items.first { $0.name == "state" }?.value

            if let error {
                self.respond(connection, status: "200 OK", body: Self.page("No se conectó", "Puedes cerrar esta pestaña y volver a Loomaion."))
                self.finish(.failure(AuthError.denied(error)))
            } else if let code {
                if state == self.expectedState {
                    self.respond(connection, status: "200 OK", body: Self.page("¡Listo! Google Drive conectado", "Ya puedes cerrar esta pestaña y volver a Loomaion."))
                    self.finish(.success(code))
                } else {
                    self.respond(connection, status: "400 Bad Request", body: Self.page("Algo falló", "Vuelve a intentarlo desde Loomaion."))
                    self.finish(.failure(AuthError.stateMismatch))
                }
            } else {
                self.respond(connection, status: "404 Not Found", body: "")
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var data = Data(header.utf8)
        data.append(bodyData)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        if let cont = codeContinuation {
            codeContinuation = nil
            cont.resume(with: result)
        } else {
            pendingResult = result
        }
        queue.asyncAfter(deadline: .now() + 1) { self.listener.cancel() }
    }

    private static func page(_ title: String, _ text: String) -> String {
        """
        <!doctype html><html lang="es"><head><meta charset="utf-8"><title>Loomaion</title>
        <style>body{font-family:-apple-system,system-ui;display:flex;align-items:center;justify-content:center;height:100vh;margin:0;background:#f5f5f7;color:#1d1d1f}
        .c{background:#fff;padding:40px 48px;border-radius:16px;box-shadow:0 4px 24px rgba(0,0,0,.08);text-align:center}h1{font-size:22px;margin:0 0 8px}p{color:#6e6e73;margin:0}</style>
        </head><body><div class="c"><h1>\(title)</h1><p>\(text)</p></div></body></html>
        """
    }
}

// MARK: - Google OAuth

@MainActor
final class GoogleAuth: ObservableObject {
    static let shared = GoogleAuth()

    static let scopes = "openid email https://www.googleapis.com/auth/drive.file"

    @Published private(set) var email: String?
    @Published private(set) var isSignedIn: Bool
    @Published private(set) var clientID: String
    @Published private(set) var clientSecret: String

    private var activeServer: LoopbackServer?
    private var accessTokenValue: String?
    private var accessTokenExpiry: Date?
    private let defaults = UserDefaults.standard

    private init() {
        clientID = defaults.string(forKey: "googleClientID") ?? ""
        clientSecret = defaults.string(forKey: "googleClientSecret") ?? ""
        email = defaults.string(forKey: "googleEmail")
        isSignedIn = defaults.bool(forKey: "googleSignedIn")
    }

    var isConfigured: Bool { !clientID.isEmpty && !clientSecret.isEmpty }

    // MARK: Credentials from the JSON downloaded from Google Cloud

    /// Reads a `client_secret_….json` file (as downloaded from Google Cloud Console).
    func importClientJSON(from url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = (root["installed"] ?? root["web"]) as? [String: Any],
              let id = body["client_id"] as? String, !id.isEmpty,
              let secret = body["client_secret"] as? String, !secret.isEmpty else {
            throw AuthError.badJSON
        }
        saveCredentials(clientID: id, clientSecret: secret)
    }

    /// Looks for the most recent `client_secret_*.json` in ~/Downloads (and the Desktop).
    func findClientJSON() -> URL? {
        let fm = FileManager.default
        let folders = [FileManager.SearchPathDirectory.downloadsDirectory, .desktopDirectory]
            .compactMap { fm.urls(for: $0, in: .userDomainMask).first }
        var candidates: [(URL, Date)] = []
        for folder in folders {
            let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for item in items where item.lastPathComponent.hasPrefix("client_secret") && item.pathExtension.lowercased() == "json" {
                let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                candidates.append((item, date))
            }
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    /// Asks the user to pick the JSON file.
    func pickClientJSON() -> URL? {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "Elige el archivo de credenciales de Google (client_secret_….json)"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// One-click connection: finds the credentials JSON if needed, then signs in.
    /// Returns false if the user cancelled choosing the file.
    @discardableResult
    func connect() async throws -> Bool {
        // The downloaded JSON always wins (it fixes credentials pasted incorrectly before).
        if let found = findClientJSON(), (try? importClientJSON(from: found)) != nil {
            // loaded
        } else if !isConfigured {
            guard let picked = pickClientJSON() else { return false }
            try importClientJSON(from: picked)
        }
        try await signIn()
        return true
    }

    func saveCredentials(clientID: String, clientSecret: String) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if id != self.clientID || secret != self.clientSecret {
            signOut()
        }
        self.clientID = id
        self.clientSecret = secret
        defaults.set(id, forKey: "googleClientID")
        defaults.set(secret, forKey: "googleClientSecret")
    }

    func signIn() async throws {
        guard isConfigured else { throw AuthError.notConfigured }
        let state = UUID().uuidString
        let verifier = Self.randomURLSafe(64)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))

        activeServer?.cancel()
        let server = try LoopbackServer(expectedState: state)
        activeServer = server
        defer { if activeServer === server { activeServer = nil } }
        let port = try await server.start()
        let redirect = "http://127.0.0.1:\(port)"

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]
        guard let url = comps.url else { throw AuthError.notConfigured }
        NSWorkspace.shared.open(url)

        let timeout = Task {
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { server.cancel() }
        }
        defer { timeout.cancel() }

        let code = try await server.waitForCode()
        let tokens = try await tokenRequest([
            "code": code,
            "client_id": clientID,
            "client_secret": clientSecret,
            "redirect_uri": redirect,
            "grant_type": "authorization_code",
            "code_verifier": verifier
        ])
        guard let refresh = tokens.refresh_token else {
            throw AuthError.server("Google no devolvió un token de acceso permanente. Vuelve a intentarlo.")
        }
        Keychain.set(refresh, for: "refreshToken")
        accessTokenValue = tokens.access_token
        accessTokenExpiry = Date().addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600))
        email = tokens.id_token.flatMap(Self.emailFromIDToken)
        defaults.set(email, forKey: "googleEmail")
        isSignedIn = true
        defaults.set(true, forKey: "googleSignedIn")
        UserDefaults.standard.removeObject(forKey: "driveFolderID")
        NSApp.activate()
    }

    /// Stops waiting for the browser (e.g. Google showed an error and never came back).
    func cancelSignIn() {
        activeServer?.cancel()
        activeServer = nil
    }

    func signOut() {
        Keychain.set(nil, for: "refreshToken")
        accessTokenValue = nil
        accessTokenExpiry = nil
        email = nil
        isSignedIn = false
        defaults.removeObject(forKey: "googleEmail")
        defaults.set(false, forKey: "googleSignedIn")
        defaults.removeObject(forKey: "driveFolderID")
    }

    func accessToken() async throws -> String {
        if let token = accessTokenValue, let expiry = accessTokenExpiry, expiry > Date().addingTimeInterval(120) {
            return token
        }
        guard isConfigured else { throw AuthError.notConfigured }
        guard let refresh = Keychain.get("refreshToken") else {
            signOut()
            throw AuthError.notSignedIn
        }
        do {
            let tokens = try await tokenRequest([
                "client_id": clientID,
                "client_secret": clientSecret,
                "refresh_token": refresh,
                "grant_type": "refresh_token"
            ])
            accessTokenValue = tokens.access_token
            accessTokenExpiry = Date().addingTimeInterval(TimeInterval(tokens.expires_in ?? 3600))
            return tokens.access_token
        } catch AuthError.server(let body) where body.contains("invalid_grant") {
            signOut()
            throw AuthError.expired
        }
    }

    // MARK: Helpers

    private struct TokenResponse: Decodable {
        let access_token: String
        let expires_in: Int?
        let refresh_token: String?
        let id_token: String?
    }

    private func tokenRequest(_ params: [String: String]) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncode(params).data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw AuthError.server(String(data: data, encoding: .utf8) ?? "desconocido")
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    private static func formEncode(_ params: [String: String]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return params.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
    }

    private static func randomURLSafe(_ length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var rng = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in chars[Int(rng.next() % UInt64(chars.count))] })
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func emailFromIDToken(_ token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["email"] as? String
    }
}
