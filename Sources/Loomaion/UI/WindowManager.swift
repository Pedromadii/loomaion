import AppKit
import SwiftUI

/// Manages regular windows (editor, settings). While any is open the app shows up in the Dock
/// and Cmd-Tab; when all are closed it goes back to living only in the menu bar.
@MainActor
final class WindowManager: NSObject, NSWindowDelegate {
    static let shared = WindowManager()

    private var windows: [NSWindow] = []
    private var shouldCloseHandlers: [ObjectIdentifier: () -> Bool] = [:]
    private var closeHandlers: [ObjectIdentifier: () -> Void] = [:]
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?

    @discardableResult
    func present<V: View>(
        _ view: V,
        title: String,
        size: NSSize,
        resizable: Bool = true,
        shouldClose: (() -> Bool)? = nil,
        onClose: (() -> Void)? = nil
    ) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        window.contentViewController = controller
        window.setContentSize(size)
        window.center()
        window.delegate = self

        let key = ObjectIdentifier(window)
        if let shouldClose { shouldCloseHandlers[key] = shouldClose }
        if let onClose { closeHandlers[key] = onClose }
        windows.append(window)

        MainMenu.installIfNeeded()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func showSettings() {
        if let settingsWindow {
            NSApp.activate()
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }
        settingsWindow = present(
            SettingsView(state: AppState.shared, auth: GoogleAuth.shared),
            title: "Ajustes de Loomaion",
            size: NSSize(width: 620, height: 720),
            onClose: { [weak self] in self?.settingsWindow = nil }
        )
    }

    func showWelcome() {
        if let welcomeWindow {
            NSApp.activate()
            welcomeWindow.makeKeyAndOrderFront(nil)
            return
        }
        welcomeWindow = present(
            WelcomeView(state: AppState.shared, auth: GoogleAuth.shared) { [weak self] in
                self?.welcomeWindow?.close()
            },
            title: "Bienvenido a Loomaion",
            size: NSSize(width: 640, height: 500),
            resizable: false,
            onClose: { [weak self] in
                self?.welcomeWindow = nil
                // Closing without choosing means "save on the Mac".
                if AppState.shared.saveDestination == nil { AppState.shared.saveDestination = .local }
            }
        )
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        shouldCloseHandlers[ObjectIdentifier(sender)]?() ?? true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let key = ObjectIdentifier(window)
        closeHandlers[key]?()
        closeHandlers[key] = nil
        shouldCloseHandlers[key] = nil
        windows.removeAll { $0 === window }
        if windows.isEmpty {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}

@MainActor
enum EditorWindow {
    static func open(rawURL: URL, title: String) {
        let model = EditorModel(rawURL: rawURL, title: title)
        var windowRef: NSWindow?
        let view = EditorView(model: model) {
            windowRef?.performClose(nil)
        }
        windowRef = WindowManager.shared.present(
            view,
            title: "Loomaion — Editar grabación",
            size: NSSize(width: 1000, height: 720),
            shouldClose: {
                if model.isBusy {
                    Alerts.show("Un momento…", "Espera a que termine de exportarse o subirse el vídeo.")
                    return false
                }
                if model.isFinished { return true }
                return Alerts.confirm(
                    "¿Descartar esta grabación?",
                    "Se borrará la grabación original. Esta acción no se puede deshacer.",
                    confirm: "Descartar",
                    destructive: true
                )
            },
            onClose: {
                model.cleanup(deleteRaw: true)
                windowRef = nil
            }
        )
    }
}

/// SwiftUI apps that only have a MenuBarExtra may not get a standard main menu. Without an
/// Edit menu, Cmd+V would not paste into text fields, so install a minimal one if needed.
@MainActor
enum MainMenu {
    static func installIfNeeded() {
        if let menu = NSApp.mainMenu, menu.items.contains(where: { item in
            item.submenu?.items.contains(where: { $0.action == #selector(NSText.paste(_:)) }) ?? false
        }) {
            return
        }
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Ajustes…", action: #selector(AppDelegate.openSettings), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Ocultar Loomaion", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Salir de Loomaion", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edición")
        editMenu.addItem(withTitle: "Deshacer", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Rehacer", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Ventana")
        windowMenu.addItem(withTitle: "Cerrar", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimizar", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
    }
}
