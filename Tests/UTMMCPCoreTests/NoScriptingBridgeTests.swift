import Foundation
import Testing

@Suite("No Scripting Bridge and no AppleScript")
struct NoScriptingBridgeTests {

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let script = root.appendingPathComponent("scripts/check-no-scripting-bridge.sh")

    private func run(root: URL? = nil) throws -> (status: Int32, error: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [Self.script.path]
        if let root { process.environment = ["CHECK_ROOT": root.path, "PATH": "/usr/bin:/bin"] }
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, text)
    }

    @Test("The sources of this repository use neither")
    func sourcesAreClean() throws {
        let outcome = try run()
        #expect(outcome.status == 0, "\(outcome.error)")
    }

    @Test("A source that uses one fails the check, and the error says what to use instead", arguments: [
        "import ScriptingBridge", "let script = NSAppleScript(source: \"\")", "let tool = \"/usr/bin/osascript\"",
    ])
    func detectsAUse(line: String) throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sources = copy.appendingPathComponent("Sources/Invented")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        try "invented\n".write(to: copy.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let stray = sources.appendingPathComponent("StrayUseForTest.swift")
        try (line + "\n").write(to: stray, atomically: true, encoding: .utf8)
        let outcome = try run(root: copy)
        #expect(outcome.status != 0)
        #expect(outcome.error.contains("StrayUseForTest.swift"))
        #expect(outcome.error.contains("UTMConnection") && outcome.error.contains("EventUTMController"))
    }
}
