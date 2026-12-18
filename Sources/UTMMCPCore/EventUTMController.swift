import Foundation

public struct EventUTMController: UTMController {

    public struct Timeouts: Sendable {
        public var quick: Duration
        public var guest: Duration
        public var slow: Duration

        public init(quick: Duration, guest: Duration, slow: Duration) {
            self.quick = quick
            self.guest = guest
            self.slow = slow
        }

        public static let standard = Timeouts(
            quick: .seconds(ToolCatalog.quickSeconds), guest: .seconds(ToolCatalog.guestSeconds),
            slow: .seconds(ToolCatalog.slowSeconds))
    }

    static let utmTextWidth = 500
    static let bytesPerMiB = 1_048_576.0

    private let connection: any UTMConnection
    private let timeouts: Timeouts

    public init(connection: any UTMConnection = SystemUTMConnection(), timeouts: Timeouts = .standard) {
        self.connection = connection
        self.timeouts = timeouts
    }

    public func isInstalled() -> Bool { connection.isInstalled() }
    public func isRunning() -> Bool { connection.isRunning() }
    public func automationConsent() -> AutomationConsent { connection.consent() }

    private func machine(_ identifier: String) -> Specifier {
        Specifier.application.identified(UTMTerms.machine, .text(identifier))
    }

    private func send(_ event: ScriptEvent, within timeout: Duration) async throws(UTMError) -> EventValue {
        do {
            return try await connection.send(event, timeout: timeout)
        } catch let failure as EventFailure {
            switch failure.number {
            case EventFailure.permissionRefused, EventFailure.consentRequired:
                throw .notAuthorized
            case EventFailure.notRunning, EventFailure.connectionInvalid:
                throw .notRunning
            case EventFailure.noSuchObject:
                throw .noSuchObject
            case EventFailure.timedOut:
                throw .timedOut(seconds: Int(timeout.components.seconds))
            default:
                throw .refused(number: failure.number, text: Self.clipped(failure.message ?? ""))
            }
        } catch {
            throw .refused(number: 0, text: Self.clipped((error as NSError).domain))
        }
    }

    static func clipped(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > utmTextWidth ? String(clean.prefix(utmTextWidth)) + "…" : clean
    }

    private func read(_ term: PropertyTerm, of target: Specifier, within timeout: Duration) async throws(UTMError)
        -> EventValue
    {
        do {
            return try await send(UTMTerms.Commands.get.event(direct: .specifier(target.property(term.code))), within: timeout)
        } catch {
            if case .refused(let number, let text) = error {
                throw .readFailed(property: "\(term.owner) \(term.name)", number: number, text: text)
            }
            throw error
        }
    }

    private func column(_ term: PropertyTerm, of elements: Specifier) async throws(UTMError) -> [EventValue] {
        let reply = try await read(term, of: elements, within: timeouts.quick)
        return reply.listValue ?? (reply.isMissing ? [] : [reply])
    }

    private func aligned(_ columns: [[EventValue]], of owner: String) throws(UTMError) -> Int {
        let counts = Set(columns.map(\.count))
        guard counts.count == 1, let count = counts.first else {
            throw .unexpectedReply(property: owner, found: "properties of different numbers of objects")
        }
        return count
    }

    public func machines() async throws(UTMError) -> MachineListing {
        let all = Specifier.application.every(UTMTerms.machine)
        let names = try await column(UTMTerms.machineName, of: all)
        let identifiers = try await column(UTMTerms.machineID, of: all)
        let backends = try await column(UTMTerms.machineBackend, of: all)
        let statuses = try await column(UTMTerms.machineStatus, of: all)
        let count = try aligned([names, identifiers, backends, statuses], of: "virtual machine")
        var machines: [Machine] = []
        var unreadable = 0
        for position in 0..<count {
            guard let name = names[position].textValue, let identifier = identifiers[position].textValue,
                let backend = Self.word(backends[position], UTMTerms.backendNames),
                let status = Self.word(statuses[position], UTMTerms.statusNames)
            else {
                unreadable += 1
                continue
            }
            machines.append(Machine(name: name, id: identifier, backend: backend, status: status))
        }
        return MachineListing(machines: machines, unreadable: unreadable)
    }

    static func word(_ value: EventValue, _ names: [Code: String]) -> String? {
        guard case .enumerated(let code) = value else { return nil }
        return names[code] ?? code.description
    }

    public func start(machineID: String) async throws(UTMError) {
        _ = try await send(UTMTerms.Commands.start.event(direct: .specifier(machine(machineID))), within: timeouts.slow)
    }

    public func requestStop(machineID: String) async throws(UTMError) {
        _ = try await send(
            UTMTerms.Commands.stop.event(
                direct: .specifier(machine(machineID)), [("by", .enumerated(UTMTerms.StopMethod.request))]),
            within: timeouts.slow)
    }

    public func ipAddresses(machineID: String) async throws(UTMError) -> [String] {
        let reply = try await send(
            UTMTerms.Commands.queryIP.event(direct: .specifier(machine(machineID))), within: timeouts.guest)
        let items = reply.listValue ?? (reply.isMissing ? [] : [reply])
        var addresses: [String] = []
        for item in items {
            guard let address = item.textValue else {
                throw .unexpectedReply(property: "query ip", found: item.typeName)
            }
            addresses.append(address)
        }
        return addresses
    }

    public func execute(machineID: String, program: String, arguments: [String]) async throws(UTMError) -> Int {
        let reply = try await send(
            UTMTerms.Commands.execute.event(
                direct: .specifier(machine(machineID)),
                [
                    ("at", .text(program)), ("with arguments", .list(arguments.map(EventValue.text))),
                    ("output capturing", .boolean(true)),
                ]),
            within: timeouts.guest)
        guard case .specifier(let process) = reply else {
            throw .unexpectedReply(property: "execute", found: reply.typeName)
        }
        let identifier = try await read(UTMTerms.processID, of: process, within: timeouts.quick)
        guard let processID = identifier.integerValue else {
            throw .unexpectedReply(property: "guest process id", found: identifier.typeName)
        }
        return processID
    }

    public func result(machineID: String, processID: Int) async throws(UTMError) -> GuestResult {
        let process = machine(machineID).identified(UTMTerms.guestProcess, .integer(processID))
        let reply = try await send(
            UTMTerms.Commands.getResult.event(direct: .specifier(process)), within: timeouts.quick)
        guard case .record(let fields) = reply else {
            throw .unexpectedReply(property: "get result", found: reply.typeName)
        }
        let known = Self.resultFields(fields)
        guard let exited = known[UTMTerms.ResultFields.exited]?.booleanValue else {
            throw .unexpectedReply(property: "execute result exited", found: known[UTMTerms.ResultFields.exited]?.typeName ?? "no value")
        }
        return GuestResult(
            exited: exited, exitCode: known[UTMTerms.ResultFields.exitCode]?.integerValue,
            signal: known[UTMTerms.ResultFields.signalCode]?.integerValue,
            standardOutput: try Self.bytes(known[UTMTerms.ResultFields.outputData], "output data"),
            standardError: try Self.bytes(known[UTMTerms.ResultFields.errorData], "error data"))
    }

    static let userFieldKey = Code("usrf")

    static let userFieldNames: [String: Code] = [
        "exited": UTMTerms.ResultFields.exited, "exit code": UTMTerms.ResultFields.exitCode,
        "signal code": UTMTerms.ResultFields.signalCode, "output data": UTMTerms.ResultFields.outputData,
        "error data": UTMTerms.ResultFields.errorData,
    ]

    static func resultFields(_ fields: [RecordField]) -> [Code: EventValue] {
        var known: [Code: EventValue] = [:]
        for field in fields {
            if field.key == userFieldKey, let pairs = field.value.listValue {
                for position in stride(from: 0, to: pairs.count - 1, by: 2) {
                    if let name = pairs[position].textValue, let code = userFieldNames[name] {
                        known[code] = pairs[position + 1]
                    }
                }
            } else {
                known[field.key] = field.value
            }
        }
        return known
    }

    static func bytes(_ value: EventValue?, _ property: String) throws(UTMError) -> Data {
        switch value {
        case nil, .missing?: return Data()
        case .text(let encoded)?:
            guard let data = Data(base64Encoded: encoded) else {
                throw .unexpectedReply(property: property, found: "text that is not base64")
            }
            return data
        case let other?:
            throw .unexpectedReply(property: property, found: other.typeName)
        }
    }

    public func snapshots(machineID: String) async throws(UTMError) -> SnapshotListing {
        let all = machine(machineID).every(UTMTerms.snapshot)
        let identifiers = try await column(UTMTerms.snapshotID, of: all)
        let names = try await column(UTMTerms.snapshotName, of: all)
        let created = try await column(UTMTerms.snapshotCreated, of: all)
        let sizes = try await column(UTMTerms.snapshotSize, of: all)
        let running = try await column(UTMTerms.snapshotRunningState, of: all)
        let missing = try await column(UTMTerms.snapshotDataMissing, of: all)
        let count = try aligned([identifiers, names, created, sizes, running, missing], of: "snapshot")
        var snapshots: [Snapshot] = []
        var unreadable = 0
        for position in 0..<count {
            guard let identifier = identifiers[position].textValue, let name = names[position].textValue,
                case .date(let moment) = created[position], let bytes = sizes[position].realValue,
                let hasState = running[position].booleanValue, let isMissing = missing[position].booleanValue
            else {
                unreadable += 1
                continue
            }
            snapshots.append(
                Snapshot(
                    id: identifier, name: name, created: moment, sizeMiB: Int((bytes / Self.bytesPerMiB).rounded()),
                    includesRunningState: hasState, dataMissing: isMissing))
        }
        return SnapshotListing(snapshots: snapshots, unreadable: unreadable)
    }

    public func createSnapshot(machineID: String, name: String?) async throws(UTMError) -> (id: String, name: String) {
        let reply = try await send(
            UTMTerms.Commands.createSnapshot.event(
                direct: .specifier(machine(machineID)), name.map { [("named", .text($0))] } ?? []),
            within: timeouts.slow)
        guard case .specifier(let snapshot) = reply else {
            throw .unexpectedReply(property: "create snapshot", found: reply.typeName)
        }
        let identifier = try await read(UTMTerms.snapshotID, of: snapshot, within: timeouts.quick)
        let given = try await read(UTMTerms.snapshotName, of: snapshot, within: timeouts.quick)
        guard let identifierText = identifier.textValue else {
            throw .unexpectedReply(property: "snapshot id", found: identifier.typeName)
        }
        guard let nameText = given.textValue else {
            throw .unexpectedReply(property: "snapshot name", found: given.typeName)
        }
        return (identifierText, nameText)
    }

    public func restoreSnapshot(machineID: String, snapshotID: String) async throws(UTMError) {
        let snapshot = machine(machineID).identified(UTMTerms.snapshot, .text(snapshotID))
        _ = try await send(UTMTerms.Commands.restore.event(direct: .specifier(snapshot)), within: timeouts.slow)
    }
}
