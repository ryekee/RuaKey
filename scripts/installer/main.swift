import AppKit

let installer = Install(teamID: Bundle.main.infoDictionary?["SigningTeam"] as? String ?? "")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.activate(ignoringOtherApps: true)

func confirm(current: String, incoming: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Replace RuaKey \(current) in Applications?"
    alert.informativeText = "RuaKey will quit and reopen after installing version \(incoming). Your data and settings will be kept."
    alert.addButton(withTitle: "Replace")
    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn
}

func quitPreviousCopies() throws {
    let copies = NSWorkspace.shared.runningApplications.filter {
        $0.bundleIdentifier == installer.identifier || $0.bundleIdentifier == installer.identifier + ".Debug"
    }
    for copy in copies { copy.terminate() }
    let deadline = Date().addingTimeInterval(15)
    while copies.contains(where: { !$0.isTerminated }) {
        guard Date() < deadline else { throw InstallError("Quit RuaKey and try again.") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
}

func openInstalled(_ destination: URL) throws {
    var result: Result<Void, Error>?
    NSWorkspace.shared.openApplication(at: destination, configuration: .init()) { running, error in
        if let error { result = .failure(error) }
        else if running?.bundleURL?.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path {
            result = .success(())
        } else { result = .failure(InstallError("Could not open the installed copy of RuaKey.")) }
    }
    while result == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    try result?.get()
}

// The installer must exit before its read-only disk can be detached. Never
// detach an arbitrary external drive, a translocated path or a writable folder.
func ejectInstaller() {
    let root = Bundle.main.bundleURL.deletingLastPathComponent()
    guard root.deletingLastPathComponent().path == "/Volumes",
          root.lastPathComponent.hasPrefix("RuaKey "),
          let values = try? root.resourceValues(forKeys: [.volumeIsReadOnlyKey, .isVolumeKey]),
          values.isVolume == true, values.volumeIsReadOnly == true else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.currentDirectoryURL = URL(fileURLWithPath: "/")
    task.arguments = ["-c", "sleep 1; exec /usr/bin/hdiutil detach \"$1\"", "eject", root.path]
    try? task.run()
}

let source = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/RuaKey.app")
do {
    if try installer.run(source: source, destination: URL(fileURLWithPath: "/Applications/RuaKey.app"),
                       confirm: confirm, prepare: quitPreviousCopies, launch: openInstalled) {
        ejectInstaller()
    }
} catch {
    let alert = NSAlert()
    alert.messageText = "Unable to install RuaKey"
    alert.informativeText = error.localizedDescription
    alert.addButton(withTitle: "Close")
    alert.runModal()
    exit(1)
}
