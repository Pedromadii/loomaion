import Foundation

enum DriveError: LocalizedError {
    case http(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            if code == 403, body.contains("accessNotConfigured") || body.contains("has not been used") {
                return "La API de Google Drive no está activada en tu proyecto de Google Cloud. Actívala (paso 2 de Ajustes) y vuelve a intentarlo."
            }
            return "Google Drive devolvió un error (\(code)). \(body.prefix(300))"
        case .badResponse:
            return "Respuesta inesperada de Google Drive."
        }
    }
}

final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let handler: @Sendable (Double) -> Void

    init(_ handler: @escaping @Sendable (Double) -> Void) {
        self.handler = handler
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        handler(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}

@MainActor
enum DriveUploader {
    static let folderName = "Loomaion"
    private static let api = "https://www.googleapis.com/drive/v3"

    /// Uploads the file into the "Loomaion" folder of the user's Drive and returns a share link.
    static func upload(
        file: URL,
        name: String,
        makePublic: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> String {
        var token = try await GoogleAuth.shared.accessToken()
        let folderID = try await folder(token: token)
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0

        // 1. Start a resumable upload session.
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,webViewLink")!)
        start.httpMethod = "POST"
        start.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("video/mp4", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "parents": [folderID],
            "mimeType": "video/mp4"
        ])
        let (startData, startResponse) = try await URLSession.shared.data(for: start)
        guard let http = startResponse as? HTTPURLResponse else { throw DriveError.badResponse }
        guard http.statusCode == 200,
              let location = http.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: location) else {
            throw DriveError.http(http.statusCode, String(data: startData, encoding: .utf8) ?? "")
        }

        // 2. Send the file.
        var put = URLRequest(url: sessionURL)
        put.httpMethod = "PUT"
        put.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        put.timeoutInterval = 600
        let delegate = UploadProgressDelegate(progress)
        let (body, putResponse) = try await URLSession.shared.upload(for: put, fromFile: file, delegate: delegate)
        guard let putHTTP = putResponse as? HTTPURLResponse else { throw DriveError.badResponse }
        guard (200...201).contains(putHTTP.statusCode) else {
            throw DriveError.http(putHTTP.statusCode, String(data: body, encoding: .utf8) ?? "")
        }
        guard let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let id = json["id"] as? String else { throw DriveError.badResponse }
        progress(1)

        // 3. Anyone with the link can view (optional).
        token = try await GoogleAuth.shared.accessToken()
        if makePublic {
            var perm = URLRequest(url: URL(string: "\(api)/files/\(id)/permissions")!)
            perm.httpMethod = "POST"
            perm.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            perm.setValue("application/json", forHTTPHeaderField: "Content-Type")
            perm.httpBody = try JSONSerialization.data(withJSONObject: ["role": "reader", "type": "anyone"])
            _ = try? await URLSession.shared.data(for: perm)
        }

        return (json["webViewLink"] as? String) ?? "https://drive.google.com/file/d/\(id)/view"
    }

    /// Finds (or creates) the "Loomaion" folder. With the drive.file scope the app only sees
    /// files and folders it created itself, which is exactly what we want.
    private static func folder(token: String) async throws -> String {
        if let saved = UserDefaults.standard.string(forKey: "driveFolderID"),
           try await folderExists(saved, token: token) {
            return saved
        }

        var comps = URLComponents(string: "\(api)/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: "name='\(folderName)' and mimeType='application/vnd.google-apps.folder' and trashed=false"),
            URLQueryItem(name: "fields", value: "files(id)"),
            URLQueryItem(name: "spaces", value: "drive")
        ]
        var search = URLRequest(url: comps.url!)
        search.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (searchData, searchResponse) = try await URLSession.shared.data(for: search)
        let searchCode = (searchResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard searchCode == 200 else {
            throw DriveError.http(searchCode, String(data: searchData, encoding: .utf8) ?? "")
        }
        if let json = try JSONSerialization.jsonObject(with: searchData) as? [String: Any],
           let files = json["files"] as? [[String: Any]],
           let id = files.first?["id"] as? String {
            UserDefaults.standard.set(id, forKey: "driveFolderID")
            return id
        }

        var create = URLRequest(url: URL(string: "\(api)/files?fields=id")!)
        create.httpMethod = "POST"
        create.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": folderName,
            "mimeType": "application/vnd.google-apps.folder"
        ])
        let (createData, createResponse) = try await URLSession.shared.data(for: create)
        let createCode = (createResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard createCode == 200,
              let json = try JSONSerialization.jsonObject(with: createData) as? [String: Any],
              let id = json["id"] as? String else {
            throw DriveError.http(createCode, String(data: createData, encoding: .utf8) ?? "")
        }
        UserDefaults.standard.set(id, forKey: "driveFolderID")
        return id
    }

    private static func folderExists(_ id: String, token: String) async throws -> Bool {
        var request = URLRequest(url: URL(string: "\(api)/files/\(id)?fields=id,trashed")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return (json["trashed"] as? Bool) != true
    }
}
