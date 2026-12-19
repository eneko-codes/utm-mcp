import Foundation
import Synchronization
import Testing

@testable import UTMMCPCore

@Suite("What every tool declares, names and refuses")
struct ToolContractTests {

    private func required(_ tool: Tool) -> Set<String> {
        Set((tool.inputSchema.objectValue?["required"]?.arrayValue ?? []).compactMap(\.stringValue))
    }

    private func object(_ output: ToolOutput) throws -> [String: Value] {
        let text = output.text
        let json = text.firstIndex(of: "{").map { String(text[$0...]) } ?? text
        let end = json.range(of: "\n}")?.upperBound ?? json.endIndex
        return try #require(try JSONDecoder().decode(Value.self, from: Data(json[..<end].utf8)).objectValue)
    }

    @Test("Every tool declares an effect and the kind of object, and the effect matches the hints")
    func declarations() {
        let effects: [String: ToolEffect] = [
            "utm_status": .read, "utm_start_vm": .update, "utm_stop_vm": .update, "utm_get_ip_addresses": .read,
            "utm_run_command": .run, "utm_get_command_result": .update, "utm_list_snapshots": .read,
            "utm_create_snapshot": .create, "utm_restore_snapshot": .delete,
        ]
        #expect(Set(effects.keys) == Set(ToolCatalog.all().map(\.name)))
        for tool in ToolCatalog.all() {
            #expect(tool.effect == effects[tool.name], "\(tool.name)")
            #expect(!tool.objectKind.isEmpty, "\(tool.name)")
            #expect((tool.effect == .read) == (tool.annotations.readOnlyHint == true), "\(tool.name)")
            for hint in [tool.annotations.destructiveHint, tool.annotations.idempotentHint, tool.annotations.openWorldHint] {
                #expect(hint != nil, "\(tool.name) leaves a hint undeclared")
            }
            #expect(tool.unconfirmedBecause == nil, "\(tool.name)")
        }
    }

    @Test("Running a command and restoring a snapshot require the name and confirm in the schema, and nothing else does")
    func schemas() {
        for tool in ToolCatalog.all() {
            let named = ["utm_run_command", "utm_restore_snapshot"].contains(tool.name)
            #expect(required(tool).contains("expected_name") == named, "\(tool.name)")
            #expect(required(tool).contains("confirm") == named, "\(tool.name)")
            #expect((tool.annotations.destructiveHint == true) == named, "\(tool.name)")
        }
    }

    private static let refusals: [(tool: String, arguments: [String: Value])] = [
        ("utm_run_command", runArguments("Debian Lab", "rm -rf /", expected: "Other")),
        ("utm_restore_snapshot", restoreArguments("Debian Lab", snapshot: "S-1", expected: "Other")),
    ]

    @Test("A name that is not the machine's is refused with both names, and nothing reaches the guest or the snapshot")
    func mismatch() async {
        for (tool, arguments) in Self.refusals {
            let utm = FakeUTM()
            utm.set { $0.snapshots["ID-DEBIAN"] = [Snapshot(id: "S-1", name: "first", created: FakeUTM.moment, sizeMiB: 1, includesRunningState: false, dataMissing: false)] }
            let output = await UTMTools.fake(utm).call(tool, arguments)
            #expect(output.isError, "\(tool)")
            #expect(output.failure == "ToolError.nameMismatch", "\(tool)")
            #expect(output.text.contains("'Debian Lab'") && output.text.contains("'Other'"), "\(tool)")
            #expect(output.objects == [TouchedObject(name: "Debian Lab", identifier: "ID-DEBIAN")], "\(tool)")
            #expect(utm.executed.isEmpty && !utm.requests.contains { $0.hasPrefix("restore") || $0.hasPrefix("execute") }, "\(tool)")
        }
    }

    @Test("A name differing only in letter case and surrounding spaces is the same name, and an accent is not")
    func sameName() async {
        let utm = FakeUTM()
        let tools = UTMTools.fake(utm)
        let spaced = await tools.call("utm_run_command", runArguments("Debian Lab", "id", expected: "  DEBIAN LAB \n"))
        #expect(!spaced.isError, "\(spaced.text)")
        let accent = await tools.call("utm_run_command", runArguments("Debian Lab", "id", expected: "Débian Lab"))
        #expect(accent.failure == "ToolError.nameMismatch")
        #expect(utm.executed.count == 1)
    }

    @Test("Without confirm=true nothing is read from UTM and nothing is done", arguments: [false, true])
    func confirmation(missing: Bool) async {
        let utm = FakeUTM()
        var run = runArguments("Debian Lab", "id", confirm: false)
        var restore = restoreArguments("Debian Lab", snapshot: "S-1", confirm: false)
        if missing { run["confirm"] = nil; restore["confirm"] = nil }
        for (tool, arguments) in [("utm_run_command", run), ("utm_restore_snapshot", restore)] {
            let output = await UTMTools.fake(utm).call(tool, arguments)
            #expect(output.isError, "\(tool)")
            #expect(output.failure == "ToolError.confirmationRequired", "\(tool)")
            #expect(output.text.contains("Pass confirm=true"), "\(tool)")
        }
        #expect(utm.requests.isEmpty)
    }

    @Test("A missing expected_name is a missing argument, refused before UTM is asked")
    func missingName() async {
        let utm = FakeUTM()
        var arguments = runArguments()
        arguments["expected_name"] = nil
        let output = await UTMTools.fake(utm).call("utm_run_command", arguments)
        #expect(output.failure == "ToolError.missingArgument")
        #expect(utm.requests.isEmpty)
    }

    @Test("A machine outside the allow-list is refused with no object named, and without a read of UTM")
    func notAllowed() async {
        let utm = FakeUTM()
        let output = await UTMTools.fake(utm).call("utm_run_command", runArguments("OpenBSD Router", "id"))
        #expect(output.failure == "ToolError.machineNotAllowed")
        #expect(output.objects.isEmpty)
        #expect(utm.requests.isEmpty)
    }

    @Test("A result names the machine beside its id, and the snapshot beside its id")
    func objects() async throws {
        let utm = FakeUTM()
        let tools = UTMTools.fake(utm)
        let debian = TouchedObject(name: "Debian Lab", identifier: "ID-DEBIAN")
        let created = await tools.call("utm_create_snapshot", ["vm": "Debian Lab", "name": "before"])
        #expect(created.objects == [debian, TouchedObject(name: "before", identifier: "SNAP-1")])
        let listed = await tools.call("utm_list_snapshots", ["vm": "Debian Lab"])
        #expect(listed.objects == [debian, TouchedObject(name: "before", identifier: "SNAP-1")] && listed.count == 1)
        let restored = await tools.call("utm_restore_snapshot", restoreArguments("Debian Lab", snapshot: "SNAP-1"))
        #expect(restored.objects == [debian, TouchedObject(name: "before", identifier: "SNAP-1")])
        let fields = try object(restored)
        #expect(fields["snapshot"] == "SNAP-1" && fields["snapshot_name"] == "before")
        let ran = await tools.call("utm_run_command", runArguments())
        #expect(ran.objects == [debian])
        for (tool, arguments) in [
            ("utm_start_vm", ["vm": Value("Debian Lab")]), ("utm_stop_vm", ["vm": "Debian Lab"]),
            ("utm_get_ip_addresses", ["vm": "Debian Lab"]),
        ] {
            #expect(await tools.call(tool, arguments).objects == [TouchedObject(name: "Debian Lab", identifier: "ID-DEBIAN")], "\(tool)")
        }
        let status = await tools.call("utm_status")
        #expect(status.objects.map(\.name) == ["Debian Lab", "Mac Guest"])
        #expect(status.objects.map(\.identifier) == ["ID-DEBIAN", "ID-APPLE"])
    }

    @Test("A failure names the machine it was about where it is known, and the kind of error, never its text")
    func failures() async {
        let tools = UTMTools.fake(FakeUTM(machines: []))
        let missing = await tools.call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(missing.failure == "ToolError.machineMissing")
        #expect(missing.objects == [TouchedObject(name: "Debian Lab")])
    }

    @Test("A row UTM could not be read is counted in the notice of a snapshot list and in a missing machine")
    func unreadable() async {
        let utm = FakeUTM()
        utm.set {
            $0.unreadableSnapshots = 2
            $0.snapshots["ID-DEBIAN"] = [Snapshot(id: "S1", name: "a", created: FakeUTM.moment, sizeMiB: 1, includesRunningState: false, dataMissing: false)]
        }
        let listed = await UTMTools.fake(utm).call("utm_list_snapshots", ["vm": "Debian Lab"])
        #expect(listed.text.hasPrefix("2 snapshots could not be read and are not listed."))
        let gone = FakeUTM(machines: [])
        gone.set { $0.unreadableMachines = 1 }
        let missing = await UTMTools.fake(gone).call("utm_start_vm", ["vm": "Debian Lab"])
        #expect(missing.text.contains("1 virtual machines of UTM could not be read and may include it."))
    }

    @Test("Snapshot dates are ISO 8601 with this Mac's offset, and the rows are oldest first")
    func dates() async throws {
        let utm = FakeUTM()
        utm.set {
            $0.snapshots["ID-DEBIAN"] = [
                Snapshot(id: "B", name: "later", created: FakeUTM.moment.addingTimeInterval(60), sizeMiB: 1, includesRunningState: false, dataMissing: false),
                Snapshot(id: "A", name: "earlier", created: FakeUTM.moment, sizeMiB: 1, includesRunningState: false, dataMissing: false),
            ]
        }
        let output = await UTMTools.fake(utm).call("utm_list_snapshots", ["vm": "Debian Lab"])
        let rows = try #require(try JSONDecoder().decode(Value.self, from: Data(output.text.utf8)).arrayValue)
        #expect(rows.map { $0.objectValue?["id"] } == ["A", "B"])
        let created = try #require(rows[0].objectValue?["created"]?.stringValue)
        #expect(created.wasMatched(by: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(Z|[+-]\d{2}:\d{2})$"#), "\(created)")
        #expect(try Date(created, strategy: .iso8601) == FakeUTM.moment)
    }

    @Test("Status asks UTM nothing unless macOS has already allowed it, and says why", arguments: [
        AutomationConsent.notDetermined, .denied, .unknown,
    ])
    func statusAsksNothing(consent: AutomationConsent) async throws {
        let utm = FakeUTM()
        utm.set { $0.consent = consent }
        let output = await UTMTools.fake(utm).call("utm_status")
        #expect(!output.isError)
        #expect(utm.requests.isEmpty, "UTM was sent \(utm.requests)")
        let fields = try object(output)
        #expect(fields["automation"]?.stringValue == consent.rawValue)
        #expect(fields["utm_running"] == true)
        #expect(output.text.hasPrefix("UTM is running, but macOS has not allowed this server to control it"))
        let rows = try #require(fields["machines"]?.arrayValue)
        #expect(rows.allSatisfy { $0.objectValue?["status"] == "unknown" })
    }

    @Test("Status reads the machines once macOS has allowed it, and never when UTM is closed")
    func statusReads() async throws {
        let utm = FakeUTM()
        let granted = await UTMTools.fake(utm).call("utm_status")
        #expect(utm.requests == ["machines"])
        #expect(try object(granted)["automation"] == "granted")
        let closed = FakeUTM()
        closed.set { $0.running = false; $0.consent = .unknown; $0.installed = false }
        let output = await UTMTools.fake(closed).call("utm_status")
        #expect(closed.requests.isEmpty)
        #expect(try object(output)["utm_installed"] == false && object(output)["utm_running"] == false)
    }

    @Test("The call log names the machine and holds neither the command nor its output nor any other argument")
    func logHoldsNoCommand() async throws {
        let utm = FakeUTM()
        utm.set { $0.processes[100] = (0, GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: Data("invented-output-text".utf8), standardError: Data())) }
        let lines = Mutex<[String]>([])
        let handler = UTMMCPServer.handler(tools: UTMTools.fake(utm)) { line in lines.withLock { $0.append(line) } }
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}},"name":"utm_run_command","arguments":{"vm":"Debian Lab","expected_name":"Debian Lab","confirm":true,"command":"echo invented-command-text","timeout_seconds":5}}}"#
        let reply = await handler.respond(to: request)
        #expect(reply?.contains("invented-output-text") == true)
        let logged = lines.withLock { $0 }
        #expect(logged.count == 2, "a run is written before and after")
        #expect(logged[0].contains(#""phase":"begin""#) && logged[1].contains(#""phase":"end""#))
        for line in logged {
            #expect(line.contains(#""tool":"utm_run_command""#) && line.contains(#""effect":"run""#))
            #expect(line.contains("Debian Lab"))
            for text in ["invented-command-text", "invented-output-text", "echo", "timeout_seconds", "confirm"] {
                #expect(!line.contains(text), "\(text)")
            }
        }
        #expect(logged[1].contains(#""identifier":"ID-DEBIAN""#))
    }
}

extension String {
    fileprivate func wasMatched(by pattern: String) -> Bool {
        range(of: pattern, options: .regularExpression) != nil
    }
}
