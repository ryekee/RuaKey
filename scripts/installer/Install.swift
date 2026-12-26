import AppKit

struct InstallError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Install {
    let teamID: String
    let identifier = "com.ryekee.RuaKey"
    private let files = FileManager.default

    func verify(_ app: URL) throws {
        guard teamID.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else {
            throw InstallError("Missing or invalid signing team.")
        }
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        check.arguments = ["--verify", "--strict", "--deep", "-R",
            "=anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\"",
            app.path]
        try check.run()
        check.waitUntilExit()
        guard check.terminationStatus == 0 else {
            throw InstallError("RuaKey’s signature could not be verified. The installation was stopped.")
        }
    }

    func version(_ app: URL) throws -> (name: String, build: Int) {
        let url = app.appendingPathComponent("Contents/Info.plist")
        guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
              let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier,
              let name = info["CFBundleShortVersionString"] as? String,
              let number = info["CFBundleVersion"] as? String, let build = Int(number) else {
            throw InstallError("The item at \(app.path) is not a RuaKey app. It will not be replaced.")
        }
        return (name, build)
    }

    // Keep both bundles on the same filesystem. A failed launch swaps the old
    // app back without removing the previous installation first.
    func run(source: URL, destination: URL, confirm: (String, String) -> Bool,
                    prepare: () throws -> Void, launch: (URL) throws -> Void) throws -> Bool {
        let incoming = try version(source)
        let replacing = files.fileExists(atPath: destination.path)
        if replacing {
            let current = try version(destination)
            guard current.build <= incoming.build else {
                throw InstallError("RuaKey \(current.name) is newer than \(incoming.name). Your copy was kept.")
            }
            guard confirm(current.name, incoming.name) else { return false }
        }
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        var keepBackup = false
        defer { if !keepBackup { try? files.removeItem(at: staging) } }
        let candidate = staging.appendingPathComponent("RuaKey.app")
        try files.copyItem(at: source, to: candidate)
        try verify(candidate)
        try prepare()
        func swap() throws {
            guard renamex_np(candidate.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        if replacing {
            try swap()
        } else {
            try files.moveItem(at: candidate, to: destination)
        }
        do {
            try launch(destination)
        } catch {
            if replacing {
                keepBackup = true
                do { try swap() } catch {
                    throw InstallError("Could not restore the previous copy. It is at \(candidate.path).")
                }
                keepBackup = false
            } else {
                try files.moveItem(at: destination, to: candidate)
            }
            throw error
        }
        return true
    }
}
