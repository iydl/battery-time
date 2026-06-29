import SwiftUI

// MARK: - App

@main
struct BatteryTimeApp: App {
    @StateObject private var battery = BatteryManager()
    @StateObject private var updater = UpdateChecker()
    @AppStorage("showOnIcon") private var showOnIcon = true
    @AppStorage("useHourMinuteFormat") private var useHourMinuteFormat = false

    var body: some Scene {
        MenuBarExtra {
            MenuContent(battery: battery, updater: updater,
                        showOnIcon: $showOnIcon,
                        useHourMinuteFormat: $useHourMinuteFormat)
        } label: {
            IconLabel(battery: battery, showOnIcon: showOnIcon,
                      useHourMinuteFormat: useHourMinuteFormat)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(showOnIcon: $showOnIcon, useHourMinuteFormat: $useHourMinuteFormat)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}

// MARK: - Menu bar icon

struct IconLabel: View {
    @ObservedObject var battery: BatteryManager
    let showOnIcon: Bool
    let useHourMinuteFormat: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: battery.sfSymbolName)
            if showOnIcon {
                Text(battery.timeText(hourMinute: useHourMinuteFormat))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
            }
        }
    }
}

// MARK: - Dropdown menu

struct MenuContent: View {
    @ObservedObject var battery: BatteryManager
    @ObservedObject var updater: UpdateChecker
    @Binding var showOnIcon: Bool
    @Binding var useHourMinuteFormat: Bool

    var body: some View {
        Text(battery.statusLine(hourMinute: useHourMinuteFormat))

        if !showOnIcon {
            Text("Time: \(battery.timeText(hourMinute: useHourMinuteFormat))")
        }

        Divider()

        Button("Refresh") { battery.refresh() }

        Button("Settings…") { openSettings() }

        if updater.isChecking {
            Text("Checking for updates…")
        } else {
            Button("Check for Updates") { updater.checkForUpdates() }
        }

        Divider()

        Button("Quit") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

// MARK: - Settings window

struct SettingsView: View {
    @Binding var showOnIcon: Bool
    @Binding var useHourMinuteFormat: Bool

    var body: some View {
        Form {
            Section("Menu Bar") {
                Toggle("Show time on menu bar icon", isOn: $showOnIcon)
            }
            Section("Time Format") {
                Toggle("Use hour/minute format (1h 30m instead of 1:30)", isOn: $useHourMinuteFormat)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .fixedSize()
        .navigationTitle("BatteryTime Settings")
    }
}

// MARK: - Helpers

private func openSettings() {
    let sel: Selector
    if #available(macOS 14, *) {
        sel = Selector(("showSettingsWindow:"))
    } else {
        sel = Selector(("showPreferencesWindow:"))
    }
    NSApp.activate(ignoringOtherApps: true)
    NSApp.sendAction(sel, to: nil, from: nil)
}

// MARK: - Update checker

// Point this at your release manifest. GitHub example:
// "https://api.github.com/repos/YOUR_USERNAME/battery-time/releases/latest"
private let kUpdateCheckURL = "https://api.github.com/repos/iydl/battery-time/releases/latest"

class UpdateChecker: ObservableObject {
    @Published var isChecking = false

    func checkForUpdates() {
        guard !kUpdateCheckURL.isEmpty, let url = URL(string: kUpdateCheckURL) else {
            showAlert(title: "Updates Not Configured",
                      message: "No update server is configured for this build.")
            return
        }

        isChecking = true
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, error in
            DispatchQueue.main.async {
                self?.isChecking = false
                guard
                    let data,
                    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let tag = json["tag_name"] as? String,
                    let assets = json["assets"] as? [[String: Any]],
                    let dmg = assets.first(where: { ($0["name"] as? String)?.hasSuffix(".dmg") == true }),
                    let dlStr = dmg["browser_download_url"] as? String,
                    let dlURL = URL(string: dlStr)
                else {
                    self?.showAlert(title: "Check Failed",
                                   message: error?.localizedDescription ?? "Could not reach the update server.")
                    return
                }

                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
                let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))

                if self?.isNewer(latest, than: current) == true {
                    self?.offerUpdate(current: current, latest: latest, downloadURL: dlURL)
                } else {
                    self?.showAlert(title: "You're Up to Date",
                                   message: "BatteryTime \(current) is the latest version.")
                }
            }
        }.resume()
    }

    private func offerUpdate(current: String, latest: String, downloadURL: URL) {
        let alert = NSAlert()
        alert.messageText = "Update Available — v\(latest)"
        alert.informativeText = "You have v\(current). Would you like to download and install v\(latest) now?"
        alert.addButton(withTitle: "Install Update")
        alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        downloadAndInstall(from: downloadURL)
    }

    private func downloadAndInstall(from url: URL) {
        let task = URLSession.shared.downloadTask(with: url) { [weak self] tmpURL, _, error in
            guard let tmpURL else {
                DispatchQueue.main.async {
                    self?.showAlert(title: "Download Failed",
                                   message: error?.localizedDescription ?? "Unknown error.")
                }
                return
            }
            let dmg = FileManager.default.temporaryDirectory
                .appendingPathComponent("BatteryTimeUpdate.dmg")
            try? FileManager.default.removeItem(at: dmg)
            try? FileManager.default.moveItem(at: tmpURL, to: dmg)
            DispatchQueue.main.async { self?.installDMG(at: dmg) }
        }
        task.resume()
    }

    private func installDMG(at dmg: URL) {
        // Quit after launching the updater script so the app bundle is not locked.
        let app = shellEscape(Bundle.main.bundlePath)
        let dmgPath = shellEscape(dmg.path)
        let script = """
        sleep 2
        VOL=$(hdiutil attach \(dmgPath) -nobrowse -noautoopen 2>/dev/null | awk '/\\/Volumes\\// {for(i=3;i<=NF;i++) printf $i (i<NF?" ":""); print ""}' | head -1)
        SRC=$(find "/Volumes/$VOL" -maxdepth 1 -name "*.app" 2>/dev/null | head -1)
        [ -n "$SRC" ] && ditto "$SRC" \(app)
        hdiutil detach "/Volumes/$VOL" -quiet 2>/dev/null
        open \(app)
        """
        let scriptFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("battery_update.sh")
        try? script.write(to: scriptFile, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                               ofItemAtPath: scriptFile.path)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = [scriptFile.path]
        try? proc.run()
        NSApplication.shared.terminate(nil)
    }

    private func shellEscape(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func isNewer(_ a: String, than b: String) -> Bool {
        let av = a.split(separator: ".").compactMap { Int($0) }
        let bv = b.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(av.count, bv.count) {
            let x = i < av.count ? av[i] : 0
            let y = i < bv.count ? bv[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
