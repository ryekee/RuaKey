// Compile with Install.swift. Pass a signed release bundle, never a destination.
import Foundation

@main
struct InstallTests {
    enum Failure: Error { case simulatedLaunch }
    static func main() throws {
        let installer = Install(teamID: ProcessInfo.processInfo.environment["TEAM_ID"] ?? "")
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let target = directory.appendingPathComponent("RuaKey.app")
        let marker = target.appendingPathComponent("old-copy")
        var opened = 0
        func install(_ replace: Bool, fail: Bool = false) throws -> Bool {
            try installer.run(source: source, destination: target, confirm: { _,_ in replace },
                            prepare: {}, launch: { url in
                precondition(url == target)
                try installer.verify(url)
                if fail { throw Failure.simulatedLaunch }
                opened += 1
            })
        }
        do { _ = try install(false, fail: true); fatalError("Expected launch failure") }
        catch Failure.simulatedLaunch { precondition(!fm.fileExists(atPath: target.path)) }
        let first = try install(false)
        precondition(first && opened == 1)
        try Data().write(to: marker)
        let canceled = try install(false)
        precondition(!canceled && opened == 1 && fm.fileExists(atPath: marker.path))
        do { _ = try install(true, fail: true); fatalError("Expected rollback") }
        catch Failure.simulatedLaunch { precondition(fm.fileExists(atPath: marker.path)) }
        let replaced = try install(true)
        precondition(replaced && opened == 2 && !fm.fileExists(atPath: marker.path))
        let plist = target.appendingPathComponent("Contents/Info.plist")
        var info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as! [String: Any]
        info["CFBundleVersion"] = "99999999"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        do { _ = try install(true); fatalError("Allowed downgrade") }
        catch let error as InstallError { precondition(error.message.contains("newer")) }
        do { try installer.verify(target); fatalError("Accepted modified app") }
        catch is InstallError {}
        print("PASS: fresh install, cancel, replace, both rollback paths, downgrade and signature rejection")
    }
}
