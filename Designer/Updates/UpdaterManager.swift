//  Sparkle auto-updates. The feed and public key live in Config/Info.plist; releases are
//  published by `go run ./cmd/designer-release`. Designer is sandboxed, so Sparkle installs
//  through its launcher XPC service (SUEnableInstallerLauncherService plus the -spks/-spki
//  mach-lookup exceptions in Config/Designer.entitlements).
//
//  The SwiftPM rendering package compiles this folder without Sparkle, so the file is skipped there.

#if canImport(Sparkle)
import AppKit
import Combine
import Sparkle
import SwiftUI

final class UpdaterManager: NSObject, ObservableObject {
    static let shared = UpdaterManager()

    private let controller: SPUStandardUpdaterController

    @Published private(set) var canCheckForUpdates = false

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set {
            objectWillChange.send()
            controller.updater.automaticallyChecksForUpdates = newValue
        }
    }

    private override init() {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        super.init()
        controller.updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }

    /// Starts the update schedule. Debug builds never check, so a build from Xcode isn't
    /// replaced by the latest release.
    func start() {
        #if !DEBUG
        controller.startUpdater()
        #endif
    }

    func checkForUpdates() {
        #if !DEBUG
        NSApp.activate()
        controller.checkForUpdates(nil)
        #endif
    }
}

/// "Check for Updates…" in the app menu.
struct CheckForUpdatesButton: View {
    @ObservedObject private var updater = UpdaterManager.shared

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

/// Settings ▸ Updates.
struct UpdateSettingsView: View {
    @ObservedObject private var updater = UpdaterManager.shared

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Designer \(version)") {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                }
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }))
            } footer: {
                Text("Designer checks once a day and asks before installing.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
