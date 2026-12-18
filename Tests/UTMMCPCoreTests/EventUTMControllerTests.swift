import Foundation
import Testing

@testable import UTMMCPCore

@Suite("The Apple events behind the controller")
struct EventUTMControllerTests {

    private func controller(
        _ configure: (inout UTMEventFake.State) -> Void = { _ in }
    ) -> (EventUTMController, UTMEventFake) {
        let fake = UTMEventFake()
        fake.configure {
            $0.machines = UTMEventFake.lab()
            configure(&$0)
        }
        return (
            EventUTMController(
                connection: fake,
                timeouts: .init(quick: .seconds(1), guest: .seconds(2), slow: .seconds(3))), fake
        )
    }

    @Test("Machines are read one property at a time for all of them, and rows keep their order")
    func machines() async throws {
        let (utm, fake) = controller()
        let listing = try await utm.machines()
        #expect(listing.machines == [
            Machine(name: "Debian Lab", id: "ID-DEBIAN", backend: "qemu", status: "started"),
            Machine(name: "Mac Guest", id: "ID-APPLE", backend: "apple", status: "stopped"),
        ])
        #expect(listing.unreadable == 0)
        #expect(fake.descriptions() == [
            "get app.UTMv[*].pnam", "get app.UTMv[*].ID  ", "get app.UTMv[*].BaKe", "get app.UTMv[*].StUs",
        ])
        #expect(fake.timeouts.allSatisfy { $0 == .seconds(1) })
    }

    @Test("No virtual machine is an empty list")
    func noMachines() async throws {
        let (utm, _) = controller { $0.machines = [] }
        #expect(try await utm.machines().machines.isEmpty)
    }

    @Test("A row whose value has an unexpected type is left out and counted, the others are returned")
    func unreadableRow() async throws {
        let (utm, _) = controller {
            $0.machines.append(
                .init(id: "ID-ODD", name: .integer(5), backend: .enumerated("QeMu"), status: .enumerated("StSc")))
        }
        let listing = try await utm.machines()
        #expect(listing.machines.map(\.name) == ["Debian Lab", "Mac Guest"])
        #expect(listing.unreadable == 1)
    }

    @Test("An enumerator the dictionary of this server does not know is shown by its code, never dropped")
    func unknownEnumerator() async throws {
        let (utm, _) = controller {
            $0.machines[0].status = .enumerated("StSz")
            $0.machines[0].backend = .enumerated("NeWb")
        }
        let first = try #require(try await utm.machines().machines.first)
        #expect(first.status == "StSz" && first.backend == "NeWb")
    }

    @Test("Every status and backend word of the dictionary is named")
    func words() {
        #expect(UTMTerms.statusNames.values.sorted() == ["paused", "pausing", "resuming", "started", "starting", "stopped", "stopping"])
        #expect(UTMTerms.backendNames.values.sorted() == ["apple", "qemu", "unavailable"])
    }

    @Test("A refused read is an error that names the property and the number, never an empty value")
    func refusedRead() async {
        let (utm, _) = controller { $0.failing["app.UTMv[*].StUs"] = EventFailure(number: -10004, message: "A privilege violation occurred.") }
        await #expect(throws: UTMError.readFailed(property: "virtual machine status", number: -10004, text: "A privilege violation occurred.")) {
            try await utm.machines()
        }
    }

    @Test("What macOS and UTM answer is told apart: permission, not running, no such object, timeout, UTM's own refusal")
    func failures() async {
        let cases: [(Int, UTMError)] = [
            (-1743, .notAuthorized), (-1744, .notAuthorized), (-600, .notRunning), (-609, .notRunning),
            (-1728, .noSuchObject), (-1712, .timedOut(seconds: 3)),
            (-10000, .refused(number: -10000, text: "UTM said no")),
        ]
        for (number, expected) in cases {
            let (utm, _) = controller { $0.failing["start"] = EventFailure(number: number, message: "UTM said no") }
            await #expect(throws: expected) { try await utm.start(machineID: "ID-DEBIAN") }
        }
    }

    @Test("UTM's own text is clipped")
    func clipping() async {
        let (utm, _) = controller { $0.failing["start"] = EventFailure(number: -10000, message: String(repeating: "t", count: 2_000)) }
        await #expect(throws: UTMError.refused(number: -10000, text: String(repeating: "t", count: 500) + "…")) {
            try await utm.start(machineID: "ID-DEBIAN")
        }
    }

    @Test("Start and stop address the machine by id, and stop is always a request")
    func power() async throws {
        let (utm, fake) = controller()
        try await utm.start(machineID: "ID-APPLE")
        try await utm.requestStop(machineID: "ID-DEBIAN")
        #expect(fake.descriptions() == [
            "start app.UTMv[id \"ID-APPLE\"]", "stop app.UTMv[id \"ID-DEBIAN\"] StBy=ReQu",
        ])
        #expect(fake.timeouts == [.seconds(3), .seconds(3)])
    }

    @Test("A machine that is not there is a missing object")
    func missingMachine() async {
        let (utm, _) = controller()
        await #expect(throws: UTMError.noSuchObject) { try await utm.start(machineID: "ID-GONE") }
    }

    @Test("IP addresses come as a list of text, in UTM's order, and an unexpected item is refused by type")
    func addresses() async throws {
        let (utm, fake) = controller()
        #expect(try await utm.ipAddresses(machineID: "ID-DEBIAN") == ["192.0.2.10", "fe80::1"])
        #expect(fake.timeouts == [.seconds(2)])
        fake.configure { $0.addresses = .list([.text("10.0.0.2"), .integer(5)]) }
        await #expect(throws: UTMError.unexpectedReply(property: "query ip", found: "an integer")) {
            try await utm.ipAddresses(machineID: "ID-DEBIAN")
        }
        fake.configure { $0.addresses = .missing }
        #expect(try await utm.ipAddresses(machineID: "ID-DEBIAN").isEmpty)
    }

    @Test("A command is started with its program, its arguments in order and output capturing, and its pid is read from the process")
    func execute() async throws {
        let (utm, fake) = controller()
        let pid = try await utm.execute(machineID: "ID-DEBIAN", program: "/usr/sbin/runuser", arguments: ["-u", "agent", "--", "id"])
        #expect(pid == 700)
        #expect(fake.descriptions() == [
            "execute app.UTMv[id \"ID-DEBIAN\"] ExPt=\"/usr/sbin/runuser\" ExAg={\"-u\", \"agent\", \"--\", \"id\"} ExOc=true",
            "get app.UTMv[id \"ID-DEBIAN\"].GuPr[id 700].ID  ",
        ])
        #expect(fake.timeouts == [.seconds(2), .seconds(1)])
    }

    @Test("A finished result is decoded from its base64 data, with the exit code")
    func result() async throws {
        let (utm, fake) = controller()
        _ = try await utm.execute(machineID: "ID-DEBIAN", program: "p", arguments: [])
        fake.configure { $0.processes[700] = .init(result: UTMEventFake.finished(output: "héllo\n", errors: "warn", exitCode: 3)) }
        let outcome = try await utm.result(machineID: "ID-DEBIAN", processID: 700)
        #expect(outcome == GuestResult(exited: true, exitCode: 3, signal: nil, standardOutput: Data("héllo\n".utf8), standardError: Data("warn".utf8)))
        #expect(fake.descriptions().last == "get result app.UTMv[id \"ID-DEBIAN\"].GuPr[id 700]")
    }

    @Test("A command still running has no exit code and no output, and that is not an error")
    func running() async throws {
        let (utm, fake) = controller()
        fake.configure { $0.processes[9] = .init(result: .record([RecordField("ExTd", .boolean(false))])) }
        let outcome = try await utm.result(machineID: "ID-DEBIAN", processID: 9)
        #expect(outcome == GuestResult(exited: false, exitCode: nil, signal: nil, standardOutput: Data(), standardError: Data()))
    }

    @Test("A result that holds its fields as named user fields is read as well")
    func userFields() async throws {
        let (utm, fake) = controller()
        fake.configure {
            $0.processes[9] = .init(result: .record([
                RecordField("usrf", .list([
                    .text("exited"), .boolean(true), .text("exit code"), .integer(0), .text("signal code"), .integer(9),
                    .text("output data"), .text(Data("a".utf8).base64EncodedString()),
                    .text("error data"), .text(Data("b".utf8).base64EncodedString()),
                ]))
            ]))
        }
        let outcome = try await utm.result(machineID: "ID-DEBIAN", processID: 9)
        #expect(outcome == GuestResult(exited: true, exitCode: 0, signal: 9, standardOutput: Data("a".utf8), standardError: Data("b".utf8)))
    }

    @Test("An answer that is not a record, or whose data is not base64, is refused by what it is")
    func badResults() async {
        let (utm, fake) = controller()
        fake.configure {
            $0.processes[1] = .init(result: .text("done"))
            $0.processes[2] = .init(result: .record([RecordField("ExTd", .boolean(true)), RecordField("OuDa", .text("not base64!"))]))
            $0.processes[3] = .init(result: .record([RecordField("ExTd", .text("yes"))]))
        }
        await #expect(throws: UTMError.unexpectedReply(property: "get result", found: "text")) {
            try await utm.result(machineID: "ID-DEBIAN", processID: 1)
        }
        await #expect(throws: UTMError.unexpectedReply(property: "output data", found: "text that is not base64")) {
            try await utm.result(machineID: "ID-DEBIAN", processID: 2)
        }
        await #expect(throws: UTMError.unexpectedReply(property: "execute result exited", found: "text")) {
            try await utm.result(machineID: "ID-DEBIAN", processID: 3)
        }
    }

    @Test("A pid the guest agent does not know is UTM's own refusal, carrying its number and text")
    func unknownProcess() async {
        let (utm, _) = controller()
        await #expect(throws: UTMError.refused(number: -10000, text: "Invalid parameter 'pid'.")) {
            try await utm.result(machineID: "ID-DEBIAN", processID: 12)
        }
    }

    @Test("Snapshots are read one property at a time, with their size rounded to whole mebibytes and their date as a date")
    func snapshots() async throws {
        let (utm, fake) = controller()
        fake.configure {
            $0.machines[0].snapshots = [
                .init(id: "S1", name: "before", created: .date(Date(timeIntervalSince1970: 1_800_000_000)), size: .real(1_572_864 + 700_000),
                    runningState: .boolean(true), dataMissing: .boolean(false)),
                .init(id: "S2", name: "odd", created: .text("yesterday"), size: .real(0), runningState: .boolean(false), dataMissing: .boolean(true)),
            ]
        }
        let listing = try await utm.snapshots(machineID: "ID-DEBIAN")
        #expect(listing.snapshots == [
            Snapshot(id: "S1", name: "before", created: Date(timeIntervalSince1970: 1_800_000_000), sizeMiB: 2, includesRunningState: true, dataMissing: false)
        ])
        #expect(listing.unreadable == 1)
        #expect(fake.descriptions().first == "get app.UTMv[id \"ID-DEBIAN\"].SnAp[*].ID  ")
        #expect(fake.descriptions().count == 6)
    }

    @Test("A machine with no snapshot has an empty list, and a machine that does not exist is a missing object")
    func noSnapshots() async throws {
        let (utm, _) = controller()
        #expect(try await utm.snapshots(machineID: "ID-DEBIAN").snapshots.isEmpty)
        await #expect(throws: UTMError.noSuchObject) { try await utm.snapshots(machineID: "ID-GONE") }
    }

    @Test("A snapshot is made with the name asked, read back by its id and name, and restored by its id")
    func createAndRestore() async throws {
        let (utm, fake) = controller()
        let made = try await utm.createSnapshot(machineID: "ID-DEBIAN", name: "before upgrade")
        #expect(made.id == "SN-1" && made.name == "before upgrade")
        let anonymous = try await utm.createSnapshot(machineID: "ID-DEBIAN", name: nil)
        #expect(anonymous.name == "Snapshot SN-2")
        try await utm.restoreSnapshot(machineID: "ID-DEBIAN", snapshotID: "SN-1")
        #expect(fake.descriptions() == [
            "create snapshot app.UTMv[id \"ID-DEBIAN\"] SnNm=\"before upgrade\"",
            "get app.UTMv[id \"ID-DEBIAN\"].SnAp[id \"SN-1\"].ID  ",
            "get app.UTMv[id \"ID-DEBIAN\"].SnAp[id \"SN-1\"].pnam",
            "create snapshot app.UTMv[id \"ID-DEBIAN\"]",
            "get app.UTMv[id \"ID-DEBIAN\"].SnAp[id \"SN-2\"].ID  ",
            "get app.UTMv[id \"ID-DEBIAN\"].SnAp[id \"SN-2\"].pnam",
            "restore app.UTMv[id \"ID-DEBIAN\"].SnAp[id \"SN-1\"]",
        ])
        await #expect(throws: UTMError.noSuchObject) { try await utm.restoreSnapshot(machineID: "ID-DEBIAN", snapshotID: "SN-9") }
    }

    @Test("No event holds a range, a test or a subject: a specifier can only name an element, all of them or one by id")
    func noRangesAndNoTests() async throws {
        let (utm, fake) = controller()
        _ = try await utm.machines()
        _ = try await utm.snapshots(machineID: "ID-DEBIAN")
        for text in fake.descriptions() {
            #expect(!text.contains("thru") && !text.contains("whose"), "\(text)")
        }
    }

    @Test("Nothing is sent while UTM is not running: the connection refuses before any event leaves")
    func notRunning() async {
        let (utm, fake) = controller { $0.running = false }
        await #expect(throws: UTMError.notRunning) { try await utm.machines() }
        #expect(!utm.isRunning())
        #expect(fake.consent() == .granted)
    }

    @Test("The controller reports what the connection knows without sending an event")
    func availability() {
        let (utm, fake) = controller { $0.installed = false; $0.consent = .notDetermined }
        #expect(!utm.isInstalled() && utm.automationConsent() == .notDetermined)
        #expect(fake.events.isEmpty)
    }
}
