import Foundation
import Testing

@testable import UTMMCPCore

@Suite("Edges")
struct EdgeTests {
    private func lab(snapshots count: Int = 3) -> (FakeUTM, UTMTools) {
        let utm = FakeUTM()
        utm.set { state in
            state.snapshots["ID-DEBIAN"] = (0..<count).map {
                Snapshot(
                    id: "S-\($0)", name: "snap \($0)", created: FakeUTM.moment.addingTimeInterval(Double(-$0) * 86_400), sizeMiB: 1,
                    includesRunningState: false, dataMissing: false)
            }
        }
        return (utm, UTMTools.fake(utm))
    }

    private func finished(_ output: String, pid: Int = 100) -> (FakeUTM, UTMTools) {
        let utm = FakeUTM()
        utm.set {
            $0.processes[pid] = (0, GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: Data(output.utf8), standardError: Data()))
        }
        return (utm, UTMTools.fake(utm))
    }

    @Test("limit past either end is moved and reported", arguments: [(0, 1), (101, 100)])
    func limit(asked: Int, used: Int) async {
        let (_, tools) = lab()
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "limit": .int(asked)])
        #expect(output.text.hasPrefix("limit=\(asked) is outside 1–100; \(used) was used."))
    }

    @Test("an offset past the end says so")
    func offsetPastEnd() async {
        let (_, tools) = lab()
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "offset": 7])
        #expect(output.text.hasPrefix("Showing 0 of 3 snapshots: offset=7 is past the end. That is all."))
    }

    @Test("rows come oldest first, whatever order UTM gives")
    func order() async throws {
        let (_, tools) = lab()
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab"])
        let rows = try #require(try JSONDecoder().decode(Value.self, from: Data(output.text.utf8)).arrayValue)
        #expect(rows.map { $0.objectValue?["id"] } == ["S-2", "S-1", "S-0"])
    }

    @Test("no snapshot is said in words")
    func empty() async {
        let (_, tools) = lab(snapshots: 0)
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab"])
        #expect(output.text == "UTM holds no snapshot of 'Debian Lab' that this server could read.")
    }

    @Test("listing snapshots never launches UTM")
    func listDoesNotLaunch() async {
        let (utm, tools) = lab()
        utm.set { $0.running = false }
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab"])
        #expect(output.isError)
        #expect(utm.requests.isEmpty)
    }

    @Test("a snapshot name of exactly the limit is accepted, one more is refused")
    func snapshotNameLength() async {
        let (utm, tools) = lab()
        let fits = await tools.call("utm_create_snapshot", ["vm": "Debian Lab", "name": .string(String(repeating: "a", count: ToolCatalog.longestSnapshotName))])
        #expect(!fits.isError)
        let over = await tools.call("utm_create_snapshot", ["vm": "Debian Lab", "name": .string(String(repeating: "a", count: ToolCatalog.longestSnapshotName + 1))])
        #expect(over.isError)
        #expect(utm.requests.filter { $0.hasPrefix("create") }.count == 1)
    }

    @Test("a command of exactly the limit is accepted")
    func commandAtLimit() async {
        let (utm, tools) = finished("ok")
        let output = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": .string(String(repeating: "x", count: ToolCatalog.longestCommand))])
        #expect(!output.isError)
        #expect(utm.executed.count == 1)
    }

    @Test("timeout_seconds below its range is moved and reported")
    func timeoutZero() async {
        let (utm, tools) = finished("ok")
        let output = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "id", "timeout_seconds": 0])
        #expect(output.text.hasPrefix("timeout_seconds=0 is outside 1–3600; 1 was used."))
        #expect(utm.executed.first?.arguments.contains("1") == true)
    }

    @Test("max_characters past either end is moved and reported", arguments: [(0, 1), (30_001, 30_000)])
    func maxCharacters(asked: Int, used: Int) async {
        let (_, tools) = finished(String(repeating: "z", count: 40_000))
        let output = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x", "max_characters": .int(asked)])
        #expect(output.text.hasPrefix("max_characters=\(asked) is outside 1–30000; \(used) was used."))
        #expect(output.text.contains("Output: characters 1–\(used) of 40000."))
    }

    @Test("a character_offset past the end says so")
    func characterOffsetPastEnd() async {
        let (_, tools) = finished("short")
        _ = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x"])
        let output = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": 100, "character_offset": 50])
        #expect(output.text.hasPrefix("Output: characters 0 of 5: character_offset=50 is past the end. That is all."))
    }

    @Test("a pid one past its range is refused")
    func processIDPastRange() async {
        let (utm, tools) = finished("ok")
        let output = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": .int(Int(Int32.max) + 1)])
        #expect(output.isError)
        #expect(output.text.contains("outside 1–\(Int32.max)"))
        #expect(utm.requests.isEmpty)
    }

    @Test("output beyond what is kept is cut for good, and the result says so first")
    func cutForGood() async {
        let total = ToolCatalog.longestKeptOutput + 25
        let (_, tools) = finished(String(repeating: "q", count: total))
        let output = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x"])
        #expect(output.text.hasPrefix("Cut at \(ToolCatalog.longestKeptOutput) of \(total) characters; the rest cannot be read again.\nOutput: characters 1–"))
    }

    @Test("a poll that fails after the command started still returns its pid")
    func pollFailure() async throws {
        let utm = FakeUTM()
        utm.set { $0.processes[100] = (1_000, GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: Data(), standardError: Data())) }
        let controller = FailingPolls(utm)
        let tools = UTMTools(controller: controller, configuration: .success(Configuration(machines: ["Debian Lab"])), timing: .fast)
        let output = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x"])
        #expect(!output.isError)
        #expect(output.text.hasPrefix("The command started, but checking on it failed: UTM did not answer within 30 seconds. Pass vm and pid=100 to utm_get_command_result"))
        #expect(!output.text.contains("pid is unknown"))
    }

    @Test("a pid the guest still knows wins over a kept result: a restarted guest reuses pids")
    func reusedProcessID() async throws {
        let (utm, tools) = finished("old")
        _ = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x"])
        utm.set {
            $0.processes[100] = (0, GuestResult(exited: true, exitCode: 7, signal: nil, standardOutput: Data("new".utf8), standardError: Data()))
        }
        let output = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": 100])
        #expect(output.text.hasSuffix("\n\nnew"))
    }

    @Test("a kept result is read while UTM is not running")
    func keptWithoutUTM() async {
        let (utm, tools) = finished("kept")
        _ = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "x"])
        utm.set { $0.running = false }
        let output = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": 100])
        #expect(output.text.hasSuffix("\n\nkept"))
    }

    @Test("limit at exactly 1 and 100 is used as asked, and an offset at either end of its range is accepted or moved", arguments: [
        (1, 1), (100, 100),
    ])
    func limitEdges(asked: Int, used: Int) async {
        let (_, tools) = lab()
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "limit": .int(asked)])
        #expect(!output.text.hasPrefix("limit="))
        #expect(output.count == min(used, 3))
    }

    @Test("an offset outside its range is moved and reported", arguments: [(-1, 0), (100_000_001, 100_000_000)])
    func offsetEdges(asked: Int, used: Int) async {
        let (_, tools) = lab()
        let output = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "offset": .int(asked)])
        #expect(output.text.hasPrefix("offset=\(asked) is outside 0–100000000; \(used) was used."))
    }

    @Test("the second page starts where the first ended")
    func secondPage() async throws {
        let (_, tools) = lab(snapshots: 5)
        let first = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "limit": 2])
        #expect(first.text.hasPrefix("Showing 1–2 of 5 snapshots. Pass offset=2 for the next page."))
        let second = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "limit": 2, "offset": 2])
        #expect(second.text.hasPrefix("Showing 3–4 of 5 snapshots. Pass offset=4 for the next page."))
        func ids(_ output: ToolOutput) throws -> [Value?] {
            let json = try #require(output.text.range(of: "\n\n").map { String(output.text[$0.upperBound...]) })
            return try #require(try JSONDecoder().decode(Value.self, from: Data(json.utf8)).arrayValue).map { $0.objectValue?["id"] }
        }
        #expect(try ids(first) + ids(second) == ["S-4", "S-3", "S-2", "S-1"])
    }

    @Test("timeout_seconds at its highest is used as asked, and one past it is moved", arguments: [(3_600, 3_600), (3_601, 3_600)])
    func timeoutEdges(asked: Int, used: Int) async {
        let (utm, tools) = finished("ok")
        let output = await tools.call("utm_run_command", runArguments("Debian Lab", "id", ["timeout_seconds": .int(asked)]))
        #expect(output.text.hasPrefix("timeout_seconds=\(asked) is outside") == (asked != used))
        #expect(utm.executed.first?.arguments.contains("\(used)") == true)
    }

    @Test("a window at its smallest and largest size is used as asked, and a character_offset at the end of its range is past the text")
    func windowEdges() async {
        let (_, tools) = finished(String(repeating: "w", count: 100))
        let smallest = await tools.call("utm_run_command", runArguments("Debian Lab", "x", ["max_characters": 1]))
        #expect(!smallest.text.hasPrefix("max_characters="))
        #expect(smallest.text.contains("Output: characters 1–1 of 100."))
        let largest = await tools.call(
            "utm_get_command_result",
            ["vm": "Debian Lab", "pid": 100, "max_characters": .int(ToolCatalog.maxCharactersRange.upperBound)])
        #expect(!largest.text.hasPrefix("max_characters="))
        let last = await tools.call(
            "utm_get_command_result",
            ["vm": "Debian Lab", "pid": 100, "character_offset": .int(ToolCatalog.offsetRange.upperBound)])
        #expect(last.text.hasPrefix("Output: characters 0 of 100: character_offset=100000000 is past the end. That is all."))
        let over = await tools.call(
            "utm_get_command_result",
            ["vm": "Debian Lab", "pid": 100, "character_offset": .int(ToolCatalog.offsetRange.upperBound + 1)])
        #expect(over.text.hasPrefix("character_offset=100000001 is outside 0–100000000; 100000000 was used."))
    }

    @Test("a snapshot whose data is missing is refused before anything is restored")
    func dataMissing() async {
        let utm = FakeUTM()
        utm.set {
            $0.snapshots["ID-DEBIAN"] = [Snapshot(id: "S-9", name: "gone", created: FakeUTM.moment, sizeMiB: 0, includesRunningState: false, dataMissing: true)]
        }
        let output = await UTMTools.fake(utm).call("utm_restore_snapshot", restoreArguments("Debian Lab", snapshot: "S-9"))
        #expect(output.failure == "ToolError.snapshotDataMissing")
        #expect(output.objects == [TouchedObject(name: "gone", identifier: "S-9")])
        #expect(!utm.requests.contains { $0.hasPrefix("restore") })
    }

    @Test("a write says in words what was asked, with the state read back")
    func receipts() async {
        let utm = FakeUTM()
        utm.set { $0.machines[0].status = "stopped"; $0.statusAfterStop = "stopping" }
        utm.set { $0.snapshots["ID-DEBIAN"] = [Snapshot(id: "S-1", name: "first", created: FakeUTM.moment, sizeMiB: 1, includesRunningState: false, dataMissing: false)] }
        let tools = UTMTools.fake(utm)
        let started = await tools.call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(started.text.hasPrefix("Asked UTM to start 'Debian Lab'; it shows 'started'."))
        let stopped = await tools.call("utm_stop_vm", ["vm": "Debian Lab"])
        #expect(stopped.text.hasPrefix("Asked the guest of 'Debian Lab' to shut down; UTM shows 'stopping'."))
        let created = await tools.call("utm_create_snapshot", ["vm": "Debian Lab", "name": "x"])
        #expect(created.text.hasPrefix("Saved the state of 'Debian Lab' as snapshot 'x' (id SNAP-2)."))
        let restored = await tools.call("utm_restore_snapshot", restoreArguments("Debian Lab", snapshot: "S-1"))
        #expect(restored.text.hasPrefix("Asked UTM to restore 'Debian Lab' to snapshot 'first' (id S-1); UTM shows 'stopping'."))
    }

    @Test("the timeouts of run and result say what may have happened")
    func timeouts() {
        #expect(ToolError.timedOut(tool: "utm_run_command", seconds: 190).message.contains("its pid is unknown"))
        #expect(ToolError.timedOut(tool: "utm_get_command_result", seconds: 190).message.contains("may have reported it"))
    }
}

private struct FailingPolls: UTMController {
    let base: FakeUTM
    init(_ base: FakeUTM) { self.base = base }
    func isInstalled() -> Bool { base.isInstalled() }
    func isRunning() -> Bool { base.isRunning() }
    func automationConsent() -> AutomationConsent { base.automationConsent() }
    func machines() async throws(UTMError) -> MachineListing { try await base.machines() }
    func start(machineID: String) async throws(UTMError) { try await base.start(machineID: machineID) }
    func requestStop(machineID: String) async throws(UTMError) { try await base.requestStop(machineID: machineID) }
    func ipAddresses(machineID: String) async throws(UTMError) -> [String] { try await base.ipAddresses(machineID: machineID) }
    func execute(machineID: String, program: String, arguments: [String]) async throws(UTMError) -> Int {
        try await base.execute(machineID: machineID, program: program, arguments: arguments)
    }
    func result(machineID: String, processID: Int) async throws(UTMError) -> GuestResult { throw .timedOut(seconds: 30) }
    func snapshots(machineID: String) async throws(UTMError) -> SnapshotListing { try await base.snapshots(machineID: machineID) }
    func createSnapshot(machineID: String, name: String?) async throws(UTMError) -> (id: String, name: String) {
        try await base.createSnapshot(machineID: machineID, name: name)
    }
    func restoreSnapshot(machineID: String, snapshotID: String) async throws(UTMError) {
        try await base.restoreSnapshot(machineID: machineID, snapshotID: snapshotID)
    }
}
