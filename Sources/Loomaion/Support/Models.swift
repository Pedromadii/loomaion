import AppKit
import AVFoundation
import CoreGraphics

enum RecordingScene: String, CaseIterable, Identifiable, Codable {
    case screenAndCamera
    case screenOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenAndCamera: return "Pantalla + cámara"
        case .screenOnly: return "Solo pantalla"
        }
    }

    var icon: String {
        switch self {
        case .screenAndCamera: return "rectangle.inset.filled.and.person.filled"
        case .screenOnly: return "display"
        }
    }

    var usesCamera: Bool { self == .screenAndCamera }
}

enum BubbleSize: String, CaseIterable, Identifiable, Codable {
    case small, medium, large

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: return "Pequeña"
        case .medium: return "Mediana"
        case .large: return "Grande"
        }
    }

    var diameter: CGFloat {
        switch self {
        case .small: return 150
        case .medium: return 220
        case .large: return 320
        }
    }
}

enum VideoQuality: String, CaseIterable, Identifiable, Codable {
    case hd1080
    case native

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd1080: return "1080p (recomendado)"
        case .native: return "Máxima (resolución de la pantalla)"
        }
    }
}

enum SaveDestination: String, CaseIterable, Identifiable, Codable {
    case local
    case drive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: return "Mi Mac"
        case .drive: return "Google Drive"
        }
    }

    var icon: String {
        switch self {
        case .local: return "internaldrive"
        case .drive: return "icloud.and.arrow.up"
        }
    }
}

struct DeviceOption: Identifiable, Hashable {
    let id: String
    let name: String
}

struct DisplayOption: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let name: String
}

struct RecentRecording: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var date: Date
    var link: String?
    var filePath: String
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func screen(for displayID: CGDirectDisplayID?) -> NSScreen? {
        guard let displayID else { return NSScreen.main }
        return NSScreen.screens.first { $0.displayID == displayID } ?? NSScreen.main
    }
}

enum Devices {
    static func cameras() -> [DeviceOption] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func microphones() -> [DeviceOption] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func displays() -> [DisplayOption] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            return DisplayOption(id: id, name: screen.localizedName)
        }
    }
}

enum Paths {
    static var recordingsFolder: URL {
        let url = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Loomaion", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var rawFolder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Loomaion/Originales", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func newRawURL() -> URL {
        rawFolder.appendingPathComponent("grabacion-\(Int(Date().timeIntervalSince1970)).mov")
    }

    static func defaultTitle(for date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.dateFormat = "d MMM yyyy, HH.mm"
        return "Grabación \(f.string(from: date))"
    }

    static func sanitized(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = title.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Grabación" : cleaned
    }

    static func uniqueExportURL(title: String) -> URL {
        let base = sanitized(title)
        var url = recordingsFolder.appendingPathComponent("\(base).mp4")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = recordingsFolder.appendingPathComponent("\(base) (\(n)).mp4")
            n += 1
        }
        return url
    }
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
    return String(format: "%d:%02d", m, s)
}

@MainActor
enum Alerts {
    static func show(_ title: String, _ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    static func confirm(_ title: String, _ message: String, confirm: String, destructive: Bool = false) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let button = alert.addButton(withTitle: confirm)
        if destructive { button.hasDestructiveAction = true }
        alert.addButton(withTitle: "Cancelar")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func screenPermission() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Loomaion necesita permiso para grabar la pantalla"
        alert.informativeText = "Abre Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema, activa Loomaion y vuelve a abrir la app."
        alert.addButton(withTitle: "Abrir Ajustes")
        alert.addButton(withTitle: "Ahora no")
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
