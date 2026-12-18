import Foundation
import Synchronization

@testable import UTMMCPCore

func describe(_ value: EventValue) -> String {
    switch value {
    case .text(let text): return "\"\(text)\""
    case .integer(let number): return "\(number)"
    case .real(let number): return "\(number)"
    case .boolean(let flag): return "\(flag)"
    case .enumerated(let code): return "\(code)"
    case .date(let moment): return "date \(Int(moment.timeIntervalSince1970))"
    case .specifier(let specifier): return describe(specifier)
    case .type(let code): return "type \(code)"
    case .list(let items): return "{" + items.map(describe).joined(separator: ", ") + "}"
    case .record(let fields): return "{" + fields.map { "\($0.key): \(describe($0.value))" }.joined(separator: ", ") + "}"
    case .missing: return "missing"
    case .data(let code, let bytes): return "\(bytes.count) bytes of \(code)"
    }
}

func describe(_ specifier: Specifier) -> String {
    switch specifier {
    case .application:
        return "app"
    case .property(let code, let container):
        return "\(describe(container)).\(code)"
    case .element(let kind, let selector, let container):
        let chosen: String
        switch selector {
        case .index(let position): chosen = "[\(position)]"
        case .all: chosen = "[*]"
        case .identifier(let value): chosen = "[id \(describe(value))]"
        }
        return "\(describe(container)).\(kind)\(chosen)"
    }
}

final class UTMEventFake: UTMConnection, @unchecked Sendable {

    struct FakeSnapshot {
        var id: String
        var name: String
        var created: EventValue
        var size: EventValue
        var runningState: EventValue
        var dataMissing: EventValue
    }

    struct FakeMachine {
        var id: String
        var name: EventValue
        var backend: EventValue
        var status: EventValue
        var snapshots: [FakeSnapshot] = []
    }

    struct FakeProcess {
        var result: EventValue
    }

    struct State {
        var installed = true
        var running = true
        var consent = AutomationConsent.granted
        var events: [ScriptEvent] = []
        var timeouts: [Duration] = []
        var machines: [FakeMachine] = []
        var processes: [Int: FakeProcess] = [:]
        var nextProcess = 700
        var nextSnapshot = 1
        var failing: [String: EventFailure] = [:]
        var addresses: EventValue = .list([.text("192.0.2.10"), .text("fe80::1")])
    }

    private let state = Mutex(State())

    var events: [ScriptEvent] { state.withLock { $0.events } }
    var timeouts: [Duration] { state.withLock { $0.timeouts } }

    func configure(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    func isInstalled() -> Bool { state.withLock { $0.installed } }
    func isRunning() -> Bool { state.withLock { $0.running } }
    func consent() -> AutomationConsent { state.withLock { $0.consent } }

    func descriptions() -> [String] { events.map(key) }

    func key(_ event: ScriptEvent) -> String {
        let verb: String
        switch "\(event.eventClass)\(event.eventID)" {
        case "coregetd": verb = "get"
        case "UTMvstar": verb = "start"
        case "UTMvstop": verb = "stop"
        case "UTMvcrsn": verb = "create snapshot"
        case "UTMvrssn": verb = "restore"
        case "UTMgExEc": verb = "execute"
        case "UTMgIpAd": verb = "query ip"
        case "GuPrGeRs": verb = "get result"
        default: verb = "\(event.eventClass)\(event.eventID)"
        }
        var text = verb
        if let direct = event.directObject { text += " " + describe(direct) }
        for field in event.parameters { text += " \(field.key)=\(describe(field.value))" }
        return text
    }

    func send(_ event: ScriptEvent, timeout: Duration) async throws -> EventValue {
        let outcome: Result<EventValue, EventFailure> = state.withLock { state in
            state.events.append(event)
            state.timeouts.append(timeout)
            let name = key(event)
            if let failure = state.failing.first(where: { name.contains($0.key) })?.value { return .failure(failure) }
            if !state.running { return .failure(EventFailure(number: EventFailure.notRunning, message: nil)) }
            return answer(event, &state)
        }
        return try outcome.get()
    }

    private func machine(_ specifier: Specifier, _ state: State) -> Int? {
        guard case .element(let kind, .identifier(.text(let id)), .application) = specifier, kind == UTMTerms.machine
        else { return nil }
        return state.machines.firstIndex { $0.id == id }
    }

    private func missing() -> Result<EventValue, EventFailure> {
        .failure(EventFailure(number: EventFailure.noSuchObject, message: "Can't get object."))
    }

    private func answer(_ event: ScriptEvent, _ state: inout State) -> Result<EventValue, EventFailure> {
        let code = "\(event.eventClass)\(event.eventID)"
        guard case .specifier(let target)? = event.directObject else { return .failure(EventFailure(number: -1708, message: "no direct object")) }
        switch code {
        case "coregetd": return get(target, state)
        case "UTMvstar":
            guard let index = machine(target, state) else { return missing() }
            state.machines[index].status = .enumerated("StSc")
            return .success(.missing)
        case "UTMvstop":
            guard let index = machine(target, state) else { return missing() }
            guard event.parameter("StBy") == .enumerated("ReQu") else { return .failure(EventFailure(number: -1708, message: "method")) }
            state.machines[index].status = .enumerated("StSg")
            return .success(.missing)
        case "UTMvcrsn":
            guard let index = machine(target, state) else { return missing() }
            let id = "SN-\(state.nextSnapshot)"
            state.nextSnapshot += 1
            let given = event.parameter("SnNm")?.textValue ?? "Snapshot \(id)"
            state.machines[index].snapshots.append(
                FakeSnapshot(
                    id: id, name: given, created: .date(Date(timeIntervalSince1970: 1_800_000_000)), size: .real(12_582_912),
                    runningState: .boolean(true), dataMissing: .boolean(false)))
            return .success(.specifier(target.identified(UTMTerms.snapshot, .text(id))))
        case "UTMvrssn":
            guard case .element(let kind, .identifier(.text(let id)), let owner) = target, kind == UTMTerms.snapshot,
                let index = machine(owner, state), state.machines[index].snapshots.contains(where: { $0.id == id })
            else { return missing() }
            return .success(.missing)
        case "UTMgIpAd":
            guard machine(target, state) != nil else { return missing() }
            return .success(state.addresses)
        case "UTMgExEc":
            guard machine(target, state) != nil else { return missing() }
            guard event.parameter("ExOc") == .boolean(true), event.parameter("ExPt")?.textValue != nil else {
                return .failure(EventFailure(number: -1708, message: "parameters"))
            }
            let pid = state.nextProcess
            state.nextProcess += 1
            if state.processes[pid] == nil { state.processes[pid] = FakeProcess(result: Self.finished(output: "ok\n")) }
            return .success(.specifier(target.identified(UTMTerms.guestProcess, .integer(pid))))
        case "GuPrGeRs":
            guard case .element(let kind, .identifier(.integer(let pid)), let owner) = target, kind == UTMTerms.guestProcess,
                machine(owner, state) != nil, let process = state.processes[pid]
            else { return .failure(EventFailure(number: -10000, message: "Invalid parameter 'pid'.")) }
            return .success(process.result)
        default:
            return .failure(EventFailure(number: -1708, message: "unknown command"))
        }
    }

    static func finished(output: String, errors: String = "", exitCode: Int = 0) -> EventValue {
        .record([
            RecordField("ExTd", .boolean(true)), RecordField("ExCd", .integer(exitCode)),
            RecordField("OuDa", .text(Data(output.utf8).base64EncodedString())),
            RecordField("ErDa", .text(Data(errors.utf8).base64EncodedString())),
        ])
    }

    private func get(_ target: Specifier, _ state: State) -> Result<EventValue, EventFailure> {
        guard case .property(let property, let container) = target else { return missing() }
        switch container {
        case .element(let kind, .all, .application) where kind == UTMTerms.machine:
            return .success(.list(state.machines.map { machineValue($0, property) ?? .missing }))
        case .element(let kind, .all, let owner) where kind == UTMTerms.snapshot:
            guard let index = machine(owner, state) else { return missing() }
            return .success(.list(state.machines[index].snapshots.map { snapshotValue($0, property) ?? .missing }))
        case .element(let kind, .identifier(.text(let id)), let owner) where kind == UTMTerms.snapshot:
            guard let index = machine(owner, state), let found = state.machines[index].snapshots.first(where: { $0.id == id })
            else { return missing() }
            return snapshotValue(found, property).map { .success($0) } ?? missing()
        case .element(let kind, .identifier(.integer(let pid)), let owner) where kind == UTMTerms.guestProcess:
            guard machine(owner, state) != nil, state.processes[pid] != nil, property == UTMTerms.processID.code
            else { return missing() }
            return .success(.integer(pid))
        default:
            return missing()
        }
    }

    private func machineValue(_ machine: FakeMachine, _ property: Code) -> EventValue? {
        switch property {
        case UTMTerms.machineID.code: return .text(machine.id)
        case UTMTerms.machineName.code: return machine.name
        case UTMTerms.machineBackend.code: return machine.backend
        case UTMTerms.machineStatus.code: return machine.status
        default: return nil
        }
    }

    private func snapshotValue(_ snapshot: FakeSnapshot, _ property: Code) -> EventValue? {
        switch property {
        case UTMTerms.snapshotID.code: return .text(snapshot.id)
        case UTMTerms.snapshotName.code: return .text(snapshot.name)
        case UTMTerms.snapshotCreated.code: return snapshot.created
        case UTMTerms.snapshotSize.code: return snapshot.size
        case UTMTerms.snapshotRunningState.code: return snapshot.runningState
        case UTMTerms.snapshotDataMissing.code: return snapshot.dataMissing
        default: return nil
        }
    }

    static func lab() -> [FakeMachine] {
        [
            FakeMachine(id: "ID-DEBIAN", name: .text("Debian Lab"), backend: .enumerated("QeMu"), status: .enumerated("StSc")),
            FakeMachine(id: "ID-APPLE", name: .text("Mac Guest"), backend: .enumerated("ApPl"), status: .enumerated("StSa")),
        ]
    }
}
