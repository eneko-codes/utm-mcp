import Foundation

public struct ToolReply: Sendable {
    public var text: String
    public var objects: [TouchedObject]
    public var count: Int?

    public init(_ text: String, objects: [TouchedObject], count: Int? = nil) {
        self.text = text
        self.objects = objects
        self.count = count
    }
}

public struct UTMTools: ToolHandler {
    public struct Timing: Sendable {
        public var pauses: [Duration]
        public var longestWait: Duration
        public var pollingEndsAfter: Duration
        public var callLimit: Duration
        public var settleLimit: Duration
        public var settlePoll: Duration

        public init(
            pauses: [Duration], longestWait: Duration, pollingEndsAfter: Duration, callLimit: Duration,
            settleLimit: Duration = .seconds(ToolCatalog.settleSeconds), settlePoll: Duration = .milliseconds(250)
        ) {
            self.pauses = pauses
            self.longestWait = longestWait
            self.pollingEndsAfter = pollingEndsAfter
            self.callLimit = callLimit
            self.settleLimit = settleLimit
            self.settlePoll = settlePoll
        }

        public static let standard = Timing(
            pauses: [.milliseconds(200), .milliseconds(300), .milliseconds(500), .seconds(1)],
            longestWait: .seconds(ToolCatalog.longestWaitSeconds),
            pollingEndsAfter: .seconds(ToolCatalog.pollingEndsAfterSeconds),
            callLimit: .seconds(ToolCatalog.callSeconds))
    }

    static let runuser = "/usr/sbin/runuser"
    static let timeoutProgram = "/usr/bin/timeout"
    static let shell = "/bin/bash"

    static let startedStates: Set<String> = ["starting", "started", "resuming"]
    static let stoppingStates: Set<String> = ["stopping", "stopped"]

    let controller: any UTMController
    let configuration: Result<Configuration, ConfigurationError>
    let results: CommandResults
    let timing: Timing

    public init(
        controller: any UTMController, configuration: Result<Configuration, ConfigurationError>,
        results: CommandResults = CommandResults(), timing: Timing = .standard
    ) {
        self.controller = controller
        self.configuration = configuration
        self.results = results
        self.timing = timing
    }

    public func handle(_ call: ToolCall) async -> ToolOutput {
        let start = ContinuousClock.now
        let outcome = await Deadline.run(within: timing.callLimit) { () -> Result<ToolReply, ToolError> in
            do throws(ToolError) {
                return .success(try await self.dispatch(call, start: start))
            } catch {
                return .failure(error)
            }
        }
        let seconds = Int(timing.callLimit.components.seconds)
        switch outcome ?? .failure(.timedOut(tool: call.name, seconds: seconds)) {
        case .success(let reply):
            return ToolOutput(text: reply.text, objects: reply.objects, count: reply.count)
        case .failure(let error):
            Diagnostics.toolFailed(call.name, error: error, since: start)
            return ToolOutput(failure: Diagnostics.kind(of: error), text: error.message, objects: error.objects)
        }
    }

    private func dispatch(_ call: ToolCall, start: ContinuousClock.Instant) async throws(ToolError) -> ToolReply {
        let arguments = Arguments(call.arguments)
        switch call.name {
        case "utm_status": return try await status(arguments)
        case "utm_start_vm": return try await startMachine(arguments)
        case "utm_stop_vm": return try await stopMachine(arguments)
        case "utm_get_ip_addresses": return try await ipAddresses(arguments)
        case "utm_run_command": return try await runCommand(arguments, start: start)
        case "utm_get_command_result": return try await commandResult(arguments)
        case "utm_list_snapshots": return try await listSnapshots(arguments)
        case "utm_create_snapshot": return try await createSnapshot(arguments)
        case "utm_restore_snapshot": return try await restoreSnapshot(arguments)
        default: throw .unknownTool(call.name)
        }
    }

    private func status(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        try arguments.check(against: [], tool: "utm_status")
        let installed = controller.isInstalled()
        let running = controller.isRunning()
        let consent = controller.automationConsent()
        var fields: [String: Value] = [
            "utm_installed": .bool(installed), "utm_running": .bool(running),
            "automation": .string(consent.rawValue), "run_as": .null, "configuration_error": .null, "machines": [],
        ]
        var notices: [String] = []
        var objects: [TouchedObject] = []
        switch configuration {
        case .failure(let problem):
            fields["configuration_error"] = .string(problem.message)
        case .success(let configuration):
            fields["run_as"] = .string(configuration.runAs)
            var listing: MachineListing?
            if running && consent == .granted {
                do throws(UTMError) {
                    listing = try await controller.machines()
                } catch {
                    throw ToolError.from(error, tool: "utm_status")
                }
            } else if running {
                notices.append(
                    "UTM is running, but macOS has not allowed this server to control it (automation: \(consent.rawValue)), so UTM was not asked about its machines and no permission dialog was raised. The first tool that needs UTM asks macOS.")
            }
            if let unreadable = listing?.unreadable, unreadable > 0 {
                notices.append("\(unreadable) virtual machines of UTM could not be read and are not counted.")
            }
            let known = listing?.machines ?? []
            fields["machines"] = .array(
                configuration.machines.map { name in
                    guard listing != nil else { return ["name": .string(name), "status": "unknown"] }
                    let matches = known.filter { $0.name == name }
                    switch matches.count {
                    case 0: return ["name": .string(name), "status": "missing"]
                    case 1:
                        objects.append(Self.object(matches[0]))
                        return Self.json(matches[0])
                    default: return ["name": .string(name), "status": "ambiguous"]
                    }
                })
            objects += configuration.machines.filter { name in !objects.contains { $0.name == name } }
                .map { TouchedObject(name: $0) }
        }
        return ToolReply(ToolStandard.withNotices(notices, Self.render(.object(fields))), objects: objects)
    }

    private func startMachine(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_start_vm"
        try arguments.check(against: ["vm"], tool: tool)
        let machine = try await resolve(try arguments.requiredText("vm"), tool: tool)
        try await utm(tool) { () async throws(UTMError) in try await controller.start(machineID: machine.id) }
        let outcome = try await settle(machine, accepting: Self.startedStates, tool: tool)
        guard outcome.reached, let current = outcome.machine else {
            let seen = outcome.machine?.status ?? "no state"
            return ToolReply(
                ToolStandard.withNotices(
                    ["UTM still showed '\(seen)' \(ToolCatalog.settleSeconds) seconds after the start request, so no state is claimed. Read it with utm_status."],
                    Self.render(Self.jsonWithoutStatus(machine))),
                objects: [Self.object(machine)])
        }
        return ToolReply(
            ToolStandard.withNotices(
                ["Asked UTM to start '\(current.name)'; it shows '\(current.status)'."], Self.render(Self.json(current))),
            objects: [Self.object(current)])
    }

    private func stopMachine(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_stop_vm"
        try arguments.check(against: ["vm"], tool: tool)
        let machine = try await resolve(try arguments.requiredText("vm"), tool: tool)
        try await utm(tool) { () async throws(UTMError) in try await controller.requestStop(machineID: machine.id) }
        let outcome = try await settle(machine, accepting: Self.stoppingStates, tool: tool)
        let current = outcome.machine ?? machine
        var notices: [String] = []
        if !outcome.reached {
            notices.append(
                "UTM still showed '\(current.status)' \(ToolCatalog.settleSeconds) seconds after the shutdown request: the guest may be slow, or may ignore it. Read it with utm_status.")
        }
        notices.append("Asked the guest of '\(current.name)' to shut down; UTM shows '\(current.status)'.")
        return ToolReply(
            ToolStandard.withNotices(notices, Self.render(Self.json(current))), objects: [Self.object(current)])
    }

    private func ipAddresses(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_get_ip_addresses"
        try arguments.check(against: ["vm"], tool: tool)
        let machine = try await resolve(try arguments.requiredText("vm"), tool: tool)
        let addresses = try await utm(tool) { () async throws(UTMError) in
            try await controller.ipAddresses(machineID: machine.id)
        }
        return ToolReply(
            Self.render([
                "name": .string(machine.name), "id": .string(machine.id),
                "addresses": .array(addresses.map { .string($0) }),
            ]), objects: [Self.object(machine)])
    }

    private func runCommand(_ arguments: Arguments, start: ContinuousClock.Instant) async throws(ToolError) -> ToolReply {
        let tool = "utm_run_command"
        try arguments.check(
            against: [
                "vm", "expected_name", "confirm", "command", "timeout_seconds", "character_offset", "max_characters",
            ], tool: tool)
        let name = try arguments.requiredText("vm")
        let expected = try arguments.requiredText("expected_name")
        let confirmed = try arguments.bool("confirm", default: false)
        let command = try arguments.requiredText("command")
        guard command.count <= ToolCatalog.longestCommand else {
            throw .badArgument(
                name: "command",
                reason: "it holds \(command.count) characters and at most \(ToolCatalog.longestCommand) are accepted. Nothing was run.")
        }
        let seconds = try arguments.int(
            "timeout_seconds", default: ToolCatalog.defaultCommandSeconds, in: ToolCatalog.commandSecondsRange)
        let window = try arguments.window()
        let configuration = try configured()
        try requireAllowed(name, in: configuration)
        guard confirmed else {
            throw .confirmationRequired(
                tool: tool, machine: name, effect: "run a command as a guest account inside the virtual machine")
        }
        let machine = try await resolve(name, tool: tool)
        try requireName(expected, of: machine)
        guard machine.backend == "qemu" else {
            throw .utm(
                "'\(machine.name)' runs on the Apple Virtualization backend, which has no guest agent. Commands run only in QEMU VMs.")
        }

        let processID = try await utm(tool) { () async throws(UTMError) in
            try await controller.execute(
                machineID: machine.id, program: Self.runuser,
                arguments: Self.commandArguments(command, account: configuration.runAs, seconds: seconds))
        }

        let commandLimit = Duration.seconds(seconds + ToolCatalog.killAfterSeconds + 2)
        let waitEnds = ContinuousClock.now + min(commandLimit, timing.longestWait)
        let pollingEnds = start + timing.pollingEndsAfter
        var pauses = timing.pauses[...]
        while true {
            let pause = pauses.count > 1 ? pauses.removeFirst() : (pauses.first ?? .seconds(1))
            let now = ContinuousClock.now
            guard now + pause < waitEnds, now + pause < pollingEnds else { break }
            try? await Task.sleep(for: pause)
            let result: GuestResult
            do throws(UTMError) {
                result = try await controller.result(machineID: machine.id, processID: processID)
            } catch {
                let reason: String
                if case .timedOut(let seconds) = error {
                    reason = "UTM did not answer within \(seconds) seconds."
                } else {
                    reason = ToolError.from(error, tool: tool).message
                }
                return ToolReply(
                    ToolStandard.withNotices(
                        arguments.notices + [
                            "The command started, but checking on it failed: \(reason) Pass vm and pid=\(processID) to utm_get_command_result for its state and output."
                        ],
                        Self.header(machine: machine.name, processID: processID, finished: nil)),
                    objects: [Self.object(machine)])
            }
            if result.exited {
                let finished = FinishedCommand(result)
                await results.store(finished, machine: machine.name, processID: processID)
                return ToolReply(
                    render(
                        finished, machine: machine.name, processID: processID, window: window,
                        notices: arguments.notices, fromRun: true),
                    objects: [Self.object(machine)])
            }
        }
        let waited = Int((ContinuousClock.now - start).components.seconds)
        return ToolReply(
            ToolStandard.withNotices(
                arguments.notices + [
                    "The command was still running after \(waited) seconds. Pass vm and pid=\(processID) to utm_get_command_result for its state and output."
                ],
                Self.header(machine: machine.name, processID: processID, finished: nil)),
            objects: [Self.object(machine)])
    }

    private func commandResult(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_get_command_result"
        try arguments.check(against: ["vm", "pid", "character_offset", "max_characters"], tool: tool)
        let name = try arguments.requiredText("vm")
        let processID = try arguments.requiredIdentifier("pid", in: ToolCatalog.processIDRange)
        let window = try arguments.window()
        let allowed = try configured().machines
        guard allowed.contains(name) else { throw .machineNotAllowed(name: name, allowed: allowed) }

        let kept = await results.command(machine: name, processID: processID)
        guard controller.isRunning() else {
            if let kept {
                return ToolReply(
                    render(kept, machine: name, processID: processID, window: window, notices: arguments.notices, fromRun: false),
                    objects: [TouchedObject(name: name)])
            }
            throw .utmNotRunning(tool: tool)
        }
        let result: GuestResult
        let machine: Machine
        do throws(ToolError) {
            machine = try await resolve(name, tool: tool)
            do throws(UTMError) {
                result = try await controller.result(machineID: machine.id, processID: processID)
            } catch {
                if case .refused(_, let text) = error, text.localizedCaseInsensitiveContains("pid") {
                    throw ToolError.processNotFound(processID: processID, machine: name)
                }
                throw ToolError.from(error, tool: tool)
            }
        } catch {
            if let kept {
                return ToolReply(
                    render(kept, machine: name, processID: processID, window: window, notices: arguments.notices, fromRun: false),
                    objects: [TouchedObject(name: name)])
            }
            throw error
        }
        guard result.exited else {
            return ToolReply(
                ToolStandard.withNotices(
                    arguments.notices + ["The command is still running; it has no output to show yet."],
                    Self.header(machine: name, processID: processID, finished: nil)),
                objects: [Self.object(machine)])
        }
        let finished = FinishedCommand(result)
        await results.store(finished, machine: name, processID: processID)
        return ToolReply(
            render(finished, machine: name, processID: processID, window: window, notices: arguments.notices, fromRun: false),
            objects: [Self.object(machine)])
    }

    static func commandArguments(_ command: String, account: String, seconds: Int) -> [String] {
        [
            "-u", account, "--", timeoutProgram, "--kill-after=\(ToolCatalog.killAfterSeconds)", "\(seconds)",
            shell, "-lc", command,
        ]
    }

    private func render(
        _ command: FinishedCommand, machine: String, processID: Int,
        window: (characterOffset: Int, maxCharacters: Int), notices: [String], fromRun: Bool
    ) -> String {
        var notices = notices
        if command.wasCut {
            notices.append(Notice.cutForGood(limit: ToolCatalog.longestKeptOutput, total: command.totalCharacters))
        }
        if command.exitCode == 124 || command.exitCode == 137 {
            notices.append(
                "Exit code 124 means the command ran past timeout_seconds and was stopped; 137 means it ignored that and was killed \(ToolCatalog.killAfterSeconds) seconds later. Pass a larger timeout_seconds if it needs longer.")
        }
        let header = Self.header(machine: machine, processID: processID, finished: command)
        return ToolStandard.fitting(window.maxCharacters) { size in
            let part = ToolStandard.window(
                of: command.output, characterOffset: window.characterOffset, maxCharacters: size, label: "Output")
            var lines = notices
            if var notice = part.notice {
                if fromRun && notice.hasSuffix("for the rest.") {
                    notice += " Read it with utm_get_command_result, vm and pid=\(processID)."
                }
                lines.append(notice)
            }
            return ToolStandard.withNotices(lines, header + "\n\n" + part.text)
        }
    }

    static func header(machine: String, processID: Int, finished: FinishedCommand?) -> String {
        render([
            "vm": .string(machine), "pid": .int(processID),
            "state": .string(finished == nil ? "running" : "exited"),
            "exit_code": finished?.exitCode.map { .int($0) } ?? .null,
            "signal": finished?.signal.map { .int($0) } ?? .null,
        ])
    }

    private func listSnapshots(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_list_snapshots"
        try arguments.check(against: ["vm", "limit", "offset"], tool: tool)
        let name = try arguments.requiredText("vm")
        let page = try arguments.page()
        let machine = try await resolve(name, tool: tool)
        let listing = try await utm(tool) { () async throws(UTMError) in
            try await controller.snapshots(machineID: machine.id)
        }
        let snapshots = listing.snapshots.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
        var notices = arguments.notices
        if listing.unreadable > 0 {
            notices.append("\(listing.unreadable) snapshots could not be read and are not listed.")
        }
        guard !snapshots.isEmpty else {
            return ToolReply(
                ToolStandard.withNotices(notices, "UTM holds no snapshot of '\(machine.name)' that this server could read."),
                objects: [Self.object(machine)], count: 0)
        }
        var shown: [Snapshot] = []
        let text = ToolStandard.page(
            of: snapshots, limit: page.limit, offset: page.offset, things: "snapshots", notices: notices
        ) { rows in
            shown = rows
            return Self.render(.array(rows.map(Self.json)))
        }
        return ToolReply(
            text, objects: [Self.object(machine)] + shown.map { TouchedObject(name: $0.name, identifier: $0.id) },
            count: shown.count)
    }

    private func createSnapshot(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_create_snapshot"
        try arguments.check(against: ["vm", "name"], tool: tool)
        let name = try arguments.requiredText("vm")
        let snapshotName = try arguments.optionalText("name")?.trimmingCharacters(in: .whitespaces)
        if let snapshotName {
            guard snapshotName.count <= ToolCatalog.longestSnapshotName,
                !snapshotName.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
            else {
                throw .badArgument(
                    name: "name",
                    reason: "at most \(ToolCatalog.longestSnapshotName) characters and no line breaks or other control characters are accepted. Nothing was saved.")
            }
        }
        let machine = try await resolve(name, tool: tool)
        let created = try await utm(tool) { () async throws(UTMError) in
            try await controller.createSnapshot(machineID: machine.id, name: snapshotName)
        }
        return ToolReply(
            ToolStandard.withNotices(
                ["Saved the state of '\(machine.name)' as snapshot '\(created.name)' (id \(created.id))."],
                Self.render(["vm": .string(machine.name), "id": .string(created.id), "name": .string(created.name)])),
            objects: [Self.object(machine), TouchedObject(name: created.name, identifier: created.id)])
    }

    private func restoreSnapshot(_ arguments: Arguments) async throws(ToolError) -> ToolReply {
        let tool = "utm_restore_snapshot"
        try arguments.check(against: ["vm", "expected_name", "confirm", "snapshot"], tool: tool)
        let name = try arguments.requiredText("vm")
        let expected = try arguments.requiredText("expected_name")
        let confirmed = try arguments.bool("confirm", default: false)
        let snapshotID = try arguments.requiredText("snapshot").trimmingCharacters(in: .whitespaces)
        try requireAllowed(name, in: try configured())
        guard confirmed else {
            throw .confirmationRequired(
                tool: tool, machine: name,
                effect: "replace the current state, which cannot be undone, of the virtual machine")
        }
        let machine = try await resolve(name, tool: tool)
        try requireName(expected, of: machine)
        let listing = try await utm(tool) { () async throws(UTMError) in
            try await controller.snapshots(machineID: machine.id)
        }
        guard let snapshot = listing.snapshots.first(where: { $0.id == snapshotID }) else {
            throw .snapshotNotFound(snapshot: snapshotID, machine: machine.name)
        }
        guard !snapshot.dataMissing else {
            throw .snapshotDataMissing(snapshot: snapshot.name, identifier: snapshot.id, machine: machine.name)
        }
        try await utm(tool) { () async throws(UTMError) in
            try await controller.restoreSnapshot(machineID: machine.id, snapshotID: snapshotID)
        }
        let after = try await currentMachine(machine, tool: tool)
        return ToolReply(
            ToolStandard.withNotices(
                [
                    "Asked UTM to restore '\(machine.name)' to snapshot '\(snapshot.name)' (id \(snapshot.id)); UTM shows '\(after?.status ?? "no state")'."
                ],
                Self.render([
                    "vm": .string(machine.name), "snapshot": .string(snapshot.id), "snapshot_name": .string(snapshot.name),
                    "status": after.map { .string($0.status) } ?? .null,
                ])),
            objects: [Self.object(machine), TouchedObject(name: snapshot.name, identifier: snapshot.id)])
    }

    private func configured() throws(ToolError) -> Configuration {
        switch configuration {
        case .success(let configuration): return configuration
        case .failure(let problem): throw .configuration(problem)
        }
    }

    private func requireAllowed(_ name: String, in configuration: Configuration) throws(ToolError) {
        guard configuration.machines.contains(name) else {
            throw .machineNotAllowed(name: name, allowed: configuration.machines)
        }
    }

    static func isSameName(_ first: String, _ second: String) -> Bool {
        first.trimmingCharacters(in: .whitespacesAndNewlines).compare(
            second.trimmingCharacters(in: .whitespacesAndNewlines), options: [.caseInsensitive, .literal])
            == .orderedSame
    }

    private func requireName(_ expected: String, of machine: Machine) throws(ToolError) {
        guard Self.isSameName(machine.name, expected) else {
            throw .nameMismatch(machine: machine.name, identifier: machine.id, expected: expected)
        }
    }

    private func resolve(_ name: String, tool: String) async throws(ToolError) -> Machine {
        try requireAllowed(name, in: try configured())
        guard controller.isRunning() else { throw .utmNotRunning(tool: tool) }
        let listing = try await utm(tool) { () async throws(UTMError) in try await controller.machines() }
        let matches = listing.machines.filter { $0.name == name }
        guard !matches.isEmpty else { throw .machineMissing(name: name, unreadable: listing.unreadable) }
        guard matches.count == 1 else { throw .machineAmbiguous(name) }
        return matches[0]
    }

    private func currentMachine(_ machine: Machine, tool: String) async throws(ToolError) -> Machine? {
        let listing = try await utm(tool) { () async throws(UTMError) in try await controller.machines() }
        return listing.machines.first { $0.id == machine.id }
    }

    private func settle(
        _ machine: Machine, accepting accepted: Set<String>, tool: String
    ) async throws(ToolError) -> (machine: Machine?, reached: Bool) {
        let clock = ContinuousClock()
        let deadline = clock.now + timing.settleLimit
        while true {
            let current = try await currentMachine(machine, tool: tool)
            if let current, accepted.contains(current.status) { return (current, true) }
            if clock.now >= deadline { return (current, false) }
            try? await Task.sleep(for: timing.settlePoll)
        }
    }

    private func utm<T>(_ tool: String, _ body: () async throws(UTMError) -> T) async throws(ToolError) -> T {
        do throws(UTMError) {
            return try await body()
        } catch {
            throw ToolError.from(error, tool: tool)
        }
    }

    static func object(_ machine: Machine) -> TouchedObject {
        TouchedObject(name: machine.name, identifier: machine.id)
    }

    static func json(_ machine: Machine) -> Value {
        [
            "name": .string(machine.name), "id": .string(machine.id), "backend": .string(machine.backend),
            "status": .string(machine.status),
        ]
    }

    static func jsonWithoutStatus(_ machine: Machine) -> Value {
        [
            "name": .string(machine.name), "id": .string(machine.id), "backend": .string(machine.backend),
            "status": .null,
        ]
    }

    static func json(_ snapshot: Snapshot) -> Value {
        [
            "id": .string(snapshot.id), "name": .string(snapshot.name),
            "created": .string(snapshot.created.formatted(Self.createdStyle)),
            "size_mib": .int(snapshot.sizeMiB), "includes_running_state": .bool(snapshot.includesRunningState),
            "data_missing": .bool(snapshot.dataMissing),
        ]
    }

    static let createdStyle = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current)

    static func render(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }
}
