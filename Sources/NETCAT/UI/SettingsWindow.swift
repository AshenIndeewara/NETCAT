import SwiftUI

/// A menu-bar-only (accessory) app can't take focus, so its Settings window opens behind the frontmost app.
/// Become a regular app while Settings is open, then drop back to accessory when it closes.
@MainActor
enum SettingsWindow {
    private static var closeObserver: NSObjectProtocol?

    static func show(_ openSettings: OpenSettingsAction) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        openSettings()
        // The window is created on the next runloop pass.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" }) else { return }
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NSApp.activate()
            guard closeObserver == nil else { return }
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    NSApp.setActivationPolicy(.accessory)
                    if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
                    closeObserver = nil
                }
            }
        }
    }
}
