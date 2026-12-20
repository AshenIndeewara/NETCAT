import SwiftUI

@main
struct NetcatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    init() { Pref.registerDefaults() }

    var body: some Scene {
        MenuBarExtra {
            PanelView()
                .environmentObject(model)
                .environmentObject(model.speed)
                .environmentObject(model.traffic)
                .environmentObject(model.devices)
                .environmentObject(model.health)
                .environmentObject(model.history)
                .environmentObject(model.system)
                .netcatTheme()
        } label: {
            MenuBarLabel(speed: model.speed, system: model.system)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(model.devices)
                .environmentObject(model.traffic)
                .environmentObject(model.history)
                .netcatTheme()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        Notifier.requestPermission()
        MainActor.assumeIsolated { AppModel.shared.start() }
    }
}
