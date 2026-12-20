import Foundation
import Testing

@testable import UTMMCPCore

@Suite("Tools")
struct UTMToolsTests {
    private func object(_ output: ToolOutput) throws -> [String: Value] {
        let text = output.text
        let json = text.firstIndex(of: "{").map { String(text[$0...]) } ?? text
        let end = json.range(of: "\n}")?.upperBound ?? json.endIndex
        return try #require(try JSONDecoder().decode(Value.self, from: Data(json[..<end].utf8)).objectValue)
    }

    @Test("status lists only the allowed VMs, in the order of the settings")
    func statusListsAllowed() async throws {
        let utm = FakeUTM()
        let output = await UTMTools.fake(utm, machines: ["Mac Guest", "Debian Lab", "Gone"]).call("utm_status")
        #expect(!output.isError)
        #expect(!output.text.contains("Router"))
        let machines = try #require(try object(output)["machines"]?.arrayValue)
        #expect(machines.map { $0.objectValue?["name"] } == ["Mac Guest", "Debian Lab", "Gone"])
        #expect(machines[2].objectValue?["status"] == "missing")
        #expect(try object(output)["run_as"] == "agent")
    }

    @Test("status never launches UTM")
    func statusDoesNotLaunch() async throws {
        let utm = FakeUTM()
        utm.set { $0.running = false; $0.consent = .unknown }
        let output = await UTMTools.fake(utm).call("utm_status")
        #expect(utm.requests.isEmpty)
        let machines = try #require(try object(output)["machines"]?.arrayValue)
        #expect(machines.allSatisfy { $0.objectValue?["status"] == "unknown" })
    }

    @Test("every tool refuses a VM outside the allow-list without reaching UTM")
    func notAllowed() async {
        let utm = FakeUTM()
        let tools = UTMTools.fake(utm)
        let calls: [(String, [String: Value])] = [
            ("utm_start_vm", ["vm": "OpenBSD Router"]), ("utm_stop_vm", ["vm": "OpenBSD Router"]),
            ("utm_get_ip_addresses", ["vm": "OpenBSD Router"]),
            ("utm_run_command", ["vm": "OpenBSD Router", "expected_name": "OpenBSD Router", "confirm": true, "command": "id"]),
            ("utm_get_command_result", ["vm": "OpenBSD Router", "pid": 5]),
            ("utm_list_snapshots", ["vm": "OpenBSD Router"]), ("utm_create_snapshot", ["vm": "OpenBSD Router"]),
            ("utm_restore_snapshot", ["vm": "OpenBSD Router", "expected_name": "OpenBSD Router", "confirm": true, "snapshot": "S"]),
        ]
        for (name, arguments) in calls {
            let output = await tools.call(name, arguments)
            #expect(output.isError, "\(name)")
            #expect(output.text.contains("is not a virtual machine this server may use"), "\(name)")
        }
        #expect(utm.requests.isEmpty)
    }

    @Test("a name is matched exactly")
    func exactName() async {
        let output = await UTMTools.fake(FakeUTM()).call("utm_start_vm", ["vm": "debian lab"])
        #expect(output.isError)
    }

    @Test("two VMs with the allowed name are refused as ambiguous")
    func ambiguous() async {
        let utm = FakeUTM(machines: FakeUTM.lab + [Machine(name: "Debian Lab", id: "ID-2", backend: "qemu", status: "stopped")])
        let output = await UTMTools.fake(utm).call("utm_stop_vm", ["vm": "Debian Lab"])
        #expect(output.isError)
        #expect(output.text.contains("more than one"))
        #expect(!utm.requests.contains { $0.hasPrefix("stop") })
    }

    @Test("a bad configuration is reported by status and refused by every other tool")
    func badConfiguration() async throws {
        let tools = UTMTools(controller: FakeUTM(), configuration: .failure(.noMachines))
        let status = await tools.call("utm_status")
        #expect(!status.isError)
        #expect(try object(status)["configuration_error"]?.stringValue?.contains("No virtual machine") == true)
        let start = await tools.call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(start.isError)
        #expect(start.text.contains("No virtual machine is allowed"))
    }

    @Test("start reads the state it caused, and stop is always a request")
    func power() async throws {
        let utm = FakeUTM()
        utm.set { $0.machines[0].status = "stopped"; $0.statusAfterStop = "stopping" }
        let tools = UTMTools.fake(utm)
        let started = await tools.call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(try object(started)["status"] == "started")
        let stopped = await tools.call("utm_stop_vm", ["vm": "Debian Lab"])
        #expect(try object(stopped)["status"] == "stopping")
        #expect(utm.requests.contains("start ID-DEBIAN"))
        #expect(utm.requests.contains("stop ID-DEBIAN"))
    }

    @Test("a start that UTM does not show is reported as not settled, with no state claimed")
    func startNotSettled() async throws {
        let utm = FakeUTM()
        utm.set { $0.machines[0].status = "stopped"; $0.statusAfterStart = "stopped" }
        let output = await UTMTools.fake(utm).call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(!output.isError)
        #expect(output.text.hasPrefix("UTM still showed 'stopped' \(ToolCatalog.settleSeconds) seconds after the start request, so no state is claimed."))
        #expect(try object(output)["status"] == .null)
    }

    @Test("a stop the guest has not acted on is reported with the state as read")
    func stopNotSettled() async throws {
        let output = await UTMTools.fake(FakeUTM()).call("utm_stop_vm", ["vm": "Debian Lab"])
        #expect(output.text.hasPrefix("UTM still showed 'started'"))
        #expect(try object(output)["status"] == "started")
    }

    @Test("no tool launches UTM: each says it is not running and how to open it")
    func noLaunch() async {
        let utm = FakeUTM()
        utm.set { $0.running = false }
        let tools = UTMTools.fake(utm)
        for (name, arguments) in [
            ("utm_start_vm", ["vm": Value("Debian Lab")]), ("utm_stop_vm", ["vm": "Debian Lab"]),
            ("utm_get_ip_addresses", ["vm": "Debian Lab"]), ("utm_create_snapshot", ["vm": "Debian Lab"]),
            ("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "id"]),
        ] {
            let output = await tools.call(name, arguments)
            #expect(output.isError)
            #expect(output.text.contains("UTM is not running"))
            #expect(output.text.contains("workspace_open_application") && output.text.contains("com.utmapp.UTM"))
        }
        #expect(utm.requests.isEmpty)
    }

    @Test("a command runs through runuser as the configured account, word by word")
    func commandArguments() async throws {
        let utm = FakeUTM()
        let tools = UTMTools(
            controller: utm, configuration: .success(Configuration(machines: ["Debian Lab"], runAs: "lab")),
            timing: .fast)
        let command = #"echo "a b" 'c' $HOME; rm -rf /tmp/x"#
        let output = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": .string(command), "timeout_seconds": 30])
        #expect(!output.isError)
        let run = try #require(utm.executed.first)
        #expect(run.program == "/usr/sbin/runuser")
        #expect(run.arguments == ["-u", "lab", "--", "/usr/bin/timeout", "--kill-after=5", "30", "/bin/bash", "-lc", command])
        #expect(try object(output)["exit_code"] == 0)
        #expect(output.text.hasSuffix("\n\nok\n"))
    }

    @Test("a command stopped by its timeout is explained in the result", arguments: [124, 137])
    func timeoutExitCodes(code: Int) async {
        let utm = FakeUTM()
        utm.set { $0.processes[100] = (0, GuestResult(exited: true, exitCode: code, signal: nil, standardOutput: Data(), standardError: Data())) }
        let output = await UTMTools.fake(utm).call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "sleep 99", "timeout_seconds": 1])
        #expect(!output.isError)
        #expect(output.text.contains("timeout_seconds"))
        #expect(output.text.contains("Exit code 124"))
    }

    @Test("an Apple VM is refused before anything runs")
    func appleRefused() async {
        let utm = FakeUTM()
        let output = await UTMTools.fake(utm).call("utm_run_command", ["vm": "Mac Guest", "expected_name": "Mac Guest", "confirm": true, "command": "id"])
        #expect(output.isError)
        #expect(output.text.contains("Apple Virtualization"))
        #expect(utm.executed.isEmpty)
    }

    @Test("a command still running returns its pid, and its result is read later")
    func longCommand() async throws {
        let utm = FakeUTM()
        utm.set {
            $0.processes[100] = (
                1_000_000,
                GuestResult(exited: true, exitCode: 3, signal: nil, standardOutput: Data("done".utf8), standardError: Data("warn".utf8))
            )
        }
        let tools = UTMTools.fake(utm)
        let running = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "sleep 100"])
        #expect(!running.isError)
        #expect(running.text.contains("still running"))
        #expect(running.text.contains("pid=100"))
        #expect(try object(running)["state"] == "running")

        let still = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": 100])
        #expect(try object(still)["state"] == "running")

        utm.set { $0.processes[100]?.pollsUntilExit = 0 }
        let done = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": 100])
        #expect(try object(done)["exit_code"] == 3)
        #expect(done.text.hasSuffix("done\n--- stderr ---\nwarn"))

        let again = await tools.call("utm_get_command_result", ["vm": "Debian Lab", "pid": 100])
        #expect(again.text == done.text)
    }

    @Test("a pid nobody knows is refused")
    func unknownProcess() async {
        let output = await UTMTools.fake(FakeUTM()).call("utm_get_command_result", ["vm": "Debian Lab", "pid": 4242])
        #expect(output.isError)
        #expect(output.text.contains("pid 4242"))
    }

    @Test("a pid outside its range is refused, not moved")
    func processIDRange() async {
        let output = await UTMTools.fake(FakeUTM()).call("utm_get_command_result", ["vm": "Debian Lab", "pid": 0])
        #expect(output.isError)
        #expect(output.text.contains("outside"))
    }

    @Test("a command longer than the limit is refused and not run")
    func longCommandText() async {
        let utm = FakeUTM()
        let text = String(repeating: "x", count: ToolCatalog.longestCommand + 1)
        let output = await UTMTools.fake(utm).call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": .string(text)])
        #expect(output.isError)
        #expect(utm.executed.isEmpty)
    }

    @Test("a long output is read in windows that meet")
    func outputWindows() async throws {
        let utm = FakeUTM()
        let body = (0..<3_000).map { "line \($0)" }.joined(separator: "\n")
        utm.set {
            $0.processes[100] = (0, GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: Data(body.utf8), standardError: Data()))
        }
        let tools = UTMTools.fake(utm)
        let first = await tools.call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "seq"])
        let total = body.count
        #expect(first.text.hasPrefix(
            "Output: characters 1–\(ToolCatalog.defaultMaxCharacters) of \(total). Pass character_offset=\(ToolCatalog.defaultMaxCharacters) for the rest. Read it with utm_get_command_result, vm and pid=100."))
        let second = await tools.call(
            "utm_get_command_result", ["vm": "Debian Lab", "pid": 100, "character_offset": .int(ToolCatalog.defaultMaxCharacters), "max_characters": 30_000])
        #expect(second.text.hasPrefix("Output: characters \(ToolCatalog.defaultMaxCharacters + 1)–\(total) of \(total). That is all."))
        let firstPart = try #require(first.text.components(separatedBy: "\n}\n\n").last)
        let secondPart = try #require(second.text.components(separatedBy: "\n}\n\n").last)
        #expect(firstPart + secondPart == body)
    }

    @Test("an output beyond what is kept is cut for good, and says so")
    func keptOutput() {
        let big = Data(String(repeating: "y", count: ToolCatalog.longestKeptOutput + 10).utf8)
        let finished = FinishedCommand(GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: big, standardError: Data()))
        #expect(finished.output.count == ToolCatalog.longestKeptOutput)
        #expect(finished.wasCut)
        #expect(finished.totalCharacters == ToolCatalog.longestKeptOutput + 10)
    }

    @Test("the store keeps the newest results and drops the oldest")
    func storeCapacity() async {
        let store = CommandResults(capacity: 2)
        let command = FinishedCommand(exitCode: 0, signal: nil, output: "", totalCharacters: 0)
        await store.store(command, machine: "A", processID: 1)
        await store.store(command, machine: "A", processID: 2)
        await store.store(command, machine: "A", processID: 3)
        #expect(await store.command(machine: "A", processID: 1) == nil)
        #expect(await store.command(machine: "A", processID: 3) != nil)
    }

    @Test("snapshots page, and a restore needs an id the VM holds")
    func snapshots() async throws {
        let utm = FakeUTM()
        let tools = UTMTools.fake(utm)
        for index in 1...3 {
            _ = await tools.call("utm_create_snapshot", ["vm": "Debian Lab", "name": .string("before \(index)")])
        }
        let page = await tools.call("utm_list_snapshots", ["vm": "Debian Lab", "limit": 2])
        #expect(page.text.hasPrefix("Showing 1–2 of 3 snapshots. Pass offset=2 for the next page."))

        let byName = await tools.call("utm_restore_snapshot", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "snapshot": "before 1"])
        #expect(byName.isError)
        #expect(!utm.requests.contains { $0.hasPrefix("restore") })

        let restored = await tools.call("utm_restore_snapshot", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "snapshot": "SNAP-1"])
        #expect(!restored.isError)
        #expect(utm.requests.contains("restore ID-DEBIAN SNAP-1"))
    }

    @Test("a snapshot name with a line break is refused")
    func snapshotName() async {
        let utm = FakeUTM()
        let output = await UTMTools.fake(utm).call("utm_create_snapshot", ["vm": "Debian Lab", "name": "a\nb"])
        #expect(output.isError)
        #expect(!utm.requests.contains { $0.hasPrefix("create") })
    }

    @Test("an argument a tool does not take is refused with the ones it takes")
    func unknownArgument() async {
        let output = await UTMTools.fake(FakeUTM()).call("utm_start_vm", ["vm": "Debian Lab", "force": true])
        #expect(output.isError)
        #expect(output.text == "'force' is not an argument of utm_start_vm. It takes: vm.")
    }

    @Test("a quantity outside its range is moved and reported")
    func clamped() async {
        let output = await UTMTools.fake(FakeUTM()).call("utm_run_command", ["vm": "Debian Lab", "expected_name": "Debian Lab", "confirm": true, "command": "id", "timeout_seconds": 99_999])
        #expect(output.text.hasPrefix("timeout_seconds=99999 is outside 1–3600; 3600 was used."))
    }

    @Test("Automation refused by macOS says where to turn it on")
    func notAuthorized() async {
        let utm = FakeUTM()
        utm.set { $0.failure = .notAuthorized }
        let output = await UTMTools.fake(utm).call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(output.isError)
        #expect(output.text.contains("Privacy & Security → Automation"))
    }

    @Test("a timeout of a tool that changes something says the change may still happen")
    func timeoutWording() {
        #expect(ToolError.utmTimedOut(tool: "utm_restore_snapshot", seconds: 150).message.contains("may still happen"))
        #expect(ToolError.utmTimedOut(tool: "utm_status", seconds: 30).message.contains("Nothing was changed"))
    }
}
