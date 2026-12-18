import Foundation
import Synchronization

@testable import UTMMCPCore

final class FakeUTM: UTMController {

    struct State {
        var installed = true
        var running = true
        var consent: AutomationConsent = .granted
        var machines: [Machine] = []
        var unreadableMachines = 0
        var snapshots: [String: [Snapshot]] = [:]
        var unreadableSnapshots = 0
        var processes: [Int: (pollsUntilExit: Int, result: GuestResult)] = [:]
        var nextProcessID = 100
        var executed: [(machineID: String, program: String, arguments: [String])] = []
        var requests: [String] = []
        var failure: UTMError?
        var statusAfterStart: String?
        var statusAfterStop: String?
    }

    let state = Mutex(State())

    init(machines: [Machine] = FakeUTM.lab) {
        state.withLock { $0.machines = machines }
    }

    static let lab = [
        Machine(name: "Debian Lab", id: "ID-DEBIAN", backend: "qemu", status: "started"),
        Machine(name: "OpenBSD Router", id: "ID-ROUTER", backend: "qemu", status: "started"),
        Machine(name: "Mac Guest", id: "ID-APPLE", backend: "apple", status: "started"),
    ]

    static let moment = Date(timeIntervalSince1970: 1_800_000_000)

    func set(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }
    var requests: [String] { state.withLock { $0.requests } }
    var executed: [(machineID: String, program: String, arguments: [String])] { state.withLock { $0.executed } }

    private func record(_ request: String) throws(UTMError) {
        let failure = state.withLock { state -> UTMError? in
            state.requests.append(request)
            return state.failure
        }
        if let failure { throw failure }
    }

    func isInstalled() -> Bool { state.withLock { $0.installed } }
    func isRunning() -> Bool { state.withLock { $0.running } }
    func automationConsent() -> AutomationConsent { state.withLock { $0.consent } }

    func machines() async throws(UTMError) -> MachineListing {
        try record("machines")
        return state.withLock { MachineListing(machines: $0.machines, unreadable: $0.unreadableMachines) }
    }

    func start(machineID: String) async throws(UTMError) {
        try record("start \(machineID)")
        set { state in
            if let index = state.machines.firstIndex(where: { $0.id == machineID }) {
                state.machines[index].status = state.statusAfterStart ?? "started"
            }
        }
    }

    func requestStop(machineID: String) async throws(UTMError) {
        try record("stop \(machineID)")
        set { state in
            if let index = state.machines.firstIndex(where: { $0.id == machineID }), let status = state.statusAfterStop {
                state.machines[index].status = status
            }
        }
    }

    func ipAddresses(machineID: String) async throws(UTMError) -> [String] {
        try record("ip \(machineID)")
        return ["192.0.2.10", "fe80::1"]
    }

    func execute(machineID: String, program: String, arguments: [String]) async throws(UTMError) -> Int {
        try record("execute \(machineID)")
        return state.withLock { state in
            state.executed.append((machineID, program, arguments))
            let processID = state.nextProcessID
            state.nextProcessID += 1
            if state.processes[processID] == nil {
                state.processes[processID] = (
                    0, GuestResult(exited: true, exitCode: 0, signal: nil, standardOutput: Data("ok\n".utf8), standardError: Data())
                )
            }
            return processID
        }
    }

    func result(machineID: String, processID: Int) async throws(UTMError) -> GuestResult {
        try record("result \(machineID) \(processID)")
        let answer = state.withLock { state -> GuestResult? in
            guard var process = state.processes[processID] else { return nil }
            if process.pollsUntilExit > 0 {
                process.pollsUntilExit -= 1
                state.processes[processID] = process
                return GuestResult(exited: false, exitCode: nil, signal: nil, standardOutput: Data(), standardError: Data())
            }
            state.processes[processID] = nil
            return process.result
        }
        guard let answer else { throw .refused(number: -10000, text: "Invalid parameter 'pid'") }
        return answer
    }

    func snapshots(machineID: String) async throws(UTMError) -> SnapshotListing {
        try record("snapshots \(machineID)")
        return state.withLock { SnapshotListing(snapshots: $0.snapshots[machineID] ?? [], unreadable: $0.unreadableSnapshots) }
    }

    func createSnapshot(machineID: String, name: String?) async throws(UTMError) -> (id: String, name: String) {
        try record("create \(machineID) \(name ?? "-")")
        return state.withLock { state in
            let snapshot = Snapshot(
                id: "SNAP-\((state.snapshots[machineID] ?? []).count + 1)", name: name ?? "Snapshot",
                created: Self.moment, sizeMiB: 12, includesRunningState: true, dataMissing: false)
            state.snapshots[machineID, default: []].append(snapshot)
            return (snapshot.id, snapshot.name)
        }
    }

    func restoreSnapshot(machineID: String, snapshotID: String) async throws(UTMError) {
        try record("restore \(machineID) \(snapshotID)")
    }
}

extension UTMTools {
    static func fake(
        _ utm: FakeUTM, machines: [String] = ["Debian Lab", "Mac Guest"], timing: Timing = .fast
    ) -> UTMTools {
        UTMTools(controller: utm, configuration: .success(Configuration(machines: machines)), timing: timing)
    }

    func call(_ name: String, _ arguments: [String: Value] = [:]) async -> ToolOutput {
        await handle(ToolCall(name: name, arguments: arguments))
    }
}

extension UTMTools.Timing {
    static let fast = UTMTools.Timing(
        pauses: [.milliseconds(1)], longestWait: .milliseconds(200), pollingEndsAfter: .seconds(5),
        callLimit: .seconds(10), settleLimit: .zero, settlePoll: .milliseconds(1))
}

func runArguments(
    _ vm: String = "Debian Lab", _ command: String = "id", expected: String? = nil, confirm: Bool = true,
    _ extra: [String: Value] = [:]
) -> [String: Value] {
    var arguments: [String: Value] = [
        "vm": .string(vm), "expected_name": .string(expected ?? vm), "confirm": .bool(confirm), "command": .string(command),
    ]
    arguments.merge(extra) { _, new in new }
    return arguments
}

func restoreArguments(
    _ vm: String = "Debian Lab", snapshot: String, expected: String? = nil, confirm: Bool = true
) -> [String: Value] {
    ["vm": .string(vm), "expected_name": .string(expected ?? vm), "confirm": .bool(confirm), "snapshot": .string(snapshot)]
}
