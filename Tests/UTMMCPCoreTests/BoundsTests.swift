import Foundation
import Testing

@testable import UTMMCPCore

@Suite("Bounds of the tool standard")
struct BoundsTests {
    @Test("instructions and every description fit, as sent")
    func descriptions() {
        #expect(ToolStandard.overlongTexts(instructions: UTMMCPServer.instructions, catalog: ToolCatalog.all()).isEmpty)
    }

    @Test("tool names are unique, prefixed with the app, and the schema lists exactly what the code accepts")
    func names() async {
        let tools = ToolCatalog.all()
        #expect(Set(tools.map(\.name)).count == tools.count)
        #expect(tools.allSatisfy { $0.name.hasPrefix("utm_") })
        let handler = UTMTools.fake(FakeUTM())
        for tool in tools {
            let listed = tool.inputSchema.objectValue?["properties"]?.objectValue?.keys.sorted() ?? []
            let output = await handler.call(tool.name, ["not_an_argument": true])
            #expect(output.text.contains(listed.isEmpty ? "It takes none." : "It takes: " + listed.joined(separator: ", ") + "."), "\(tool.name)")
        }
    }

    @Test("the largest window with its header and notices stays under the longest result")
    func largestWindow() async {
        let utm = FakeUTM()
        let body = String(repeating: "😀", count: 50_000)
        utm.set {
            $0.processes[100] = (0, GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: Data(body.utf8), standardError: Data()))
        }
        let output = await UTMTools.fake(utm).call(
            "utm_run_command",
            ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x", "max_characters": .int(ToolCatalog.maxCharactersRange.upperBound)])
        #expect(output.text.utf16.count <= ToolStandard.longestResult)
        #expect(output.text.contains("Pass character_offset="))
    }

    @Test("the largest snapshot page stays under the longest result")
    func largestPage() async {
        let utm = FakeUTM()
        let long = String(repeating: "n", count: ToolCatalog.longestSnapshotName)
        utm.set { state in
            state.snapshots["ID-DEBIAN"] = (0..<500).map {
                Snapshot(id: UUID().uuidString, name: "\(long)\($0)", created: FakeUTM.moment.addingTimeInterval(Double($0)), sizeMiB: 99_999, includesRunningState: true, dataMissing: false)
            }
        }
        let output = await UTMTools.fake(utm).call("utm_list_snapshots", ["vm": "Debian Lab", "limit": .int(ToolCatalog.snapshotLimitRange.upperBound)])
        #expect(output.text.utf16.count <= ToolStandard.longestResult)
        #expect(output.text.hasPrefix("Showing 1–100 of 500 snapshots. Pass offset=100 for the next page."))
        let last = await UTMTools.fake(utm).call("utm_list_snapshots", ["vm": "Debian Lab", "limit": 100, "offset": 400])
        #expect(last.text.hasPrefix("Showing 401–500 of 500 snapshots. That is all."))
    }

    @Test("errors stay under the longest error, whatever they echo")
    func errors() async {
        let huge = String(repeating: "v", count: 50_000)
        let output = await UTMTools.fake(FakeUTM()).call("utm_start_vm", ["vm": .string(huge)])
        #expect(output.isError)
        #expect(output.text.utf16.count <= ToolStandard.longestError)
        #expect(output.text.utf16.count < 1_000)
    }

    @Test("the poll never outlasts the call limit")
    func timing() {
        #expect(ToolCatalog.pollingEndsAfterSeconds + ToolCatalog.quickSeconds < ToolCatalog.callSeconds)
        #expect(Duration.seconds(ToolCatalog.callSeconds) < ToolStandard.timeLimit)
    }

    @Test("a call stuck past the limit is answered with an error that says so")
    func deadline() async {
        let tools = UTMTools(
            controller: StuckUTM(), configuration: .success(Configuration(machines: ["Debian Lab"])),
            timing: .init(pauses: [.milliseconds(1)], longestWait: .seconds(1), pollingEndsAfter: .seconds(1), callLimit: .milliseconds(300)))
        let output = await tools.call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(output.isError)
        #expect(output.text.contains("The change may still happen"))
    }
}

private struct StuckUTM: UTMController {
    func isInstalled() -> Bool { true }
    func isRunning() -> Bool { true }
    func automationConsent() -> AutomationConsent { .granted }
    func machines() async throws(UTMError) -> MachineListing { MachineListing(machines: FakeUTM.lab) }
    func start(machineID: String) async throws(UTMError) { try? await Task.sleep(for: .seconds(30)) }
    func requestStop(machineID: String) async throws(UTMError) {}
    func ipAddresses(machineID: String) async throws(UTMError) -> [String] { [] }
    func execute(machineID: String, program: String, arguments: [String]) async throws(UTMError) -> Int { 1 }
    func result(machineID: String, processID: Int) async throws(UTMError) -> GuestResult {
        GuestResult(exited: false, exitCode: nil, signal: nil, standardOutput: Data(), standardError: Data())
    }
    func snapshots(machineID: String) async throws(UTMError) -> SnapshotListing { SnapshotListing(snapshots: []) }
    func createSnapshot(machineID: String, name: String?) async throws(UTMError) -> (id: String, name: String) { ("", "") }
    func restoreSnapshot(machineID: String, snapshotID: String) async throws(UTMError) {}
}
