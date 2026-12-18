import Foundation

public enum ToolCatalog {

    public static let defaultSnapshotLimit = 20
    public static let snapshotLimitRange = 1...100
    public static let offsetRange = 0...100_000_000

    public static let defaultMaxCharacters = ToolStandard.usualPage
    public static let maxCharactersRange = 1...30_000

    public static let defaultCommandSeconds = 60
    public static let commandSecondsRange = 1...3_600
    public static let killAfterSeconds = 5

    public static let longestWaitSeconds = 120
    public static let pollingEndsAfterSeconds = 150

    public static let longestCommand = 20_000
    public static let longestSnapshotName = 100
    public static let processIDRange = 1...Int(Int32.max)

    public static let resultsKept = 20
    public static let longestKeptOutput = 1_000_000

    public static let callSeconds = 190

    public static let quickSeconds = 30
    public static let guestSeconds = 60
    public static let slowSeconds = 150

    public static let settleSeconds = 3

    private static let machine: Value = [
        "type": "string",
        "description": """
            Name of the virtual machine, exactly as utm_status lists it (capitals and spaces \
            included). Only the VMs allowed in this server's settings are accepted.
            """,
    ]

    private static func schema(_ properties: [String: Value], required: [String]) -> Value {
        [
            "type": "object", "properties": .object(properties),
            "required": .array(required.map { .string($0) }), "additionalProperties": false,
        ]
    }

    private static let window: [String: Value] = [
        "character_offset": [
            "type": "integer", "minimum": .int(offsetRange.lowerBound), "maximum": .int(offsetRange.upperBound),
            "default": 0,
            "description": "Characters of the output to skip before the window starts. Default 0.",
        ],
        "max_characters": [
            "type": "integer", "minimum": .int(maxCharactersRange.lowerBound),
            "maximum": .int(maxCharactersRange.upperBound), "default": .int(defaultMaxCharacters),
            "description": """
                The most characters of output returned, \(maxCharactersRange.lowerBound)–\
                \(maxCharactersRange.upperBound). Default \(defaultMaxCharacters).
                """,
        ],
    ]

    private static let outputFormat = """
        Returns a JSON header: vm, pid, state (exited or running), exit_code and signal (null while \
        running or when the guest gave none). Then, after a blank line, the output decoded as \
        UTF-8: standard output, followed by a line "--- stderr ---" and standard error when \
        there is any, in a window of max_characters (default \(defaultMaxCharacters)) from \
        character_offset.
        """

    private static let expectedName: Value = [
        "type": "string",
        "description": """
            The name the virtual machine has now, as utm_status lists it. Only letter case and \
            spaces around it are ignored; if UTM shows another name, nothing is done and the error \
            gives both names.
            """,
    ]

    private static let confirm: Value = [
        "type": "boolean", "default": false,
        "description": "Must be true: the call does nothing without it.",
    ]

    public static func all() -> [Tool] {
        [status, start, stop, ipAddresses, runCommand, commandResult, listSnapshots, createSnapshot, restoreSnapshot]
    }

    static let status = Tool(
        name: "utm_status", title: "UTM status",
        description: """
            Reports whether UTM is installed and running, whether macOS lets this server control \
            UTM, the guest account commands run as, and the state of each virtual machine this \
            server's settings allow. It never launches UTM and shows no permission dialog: it asks \
            UTM about its machines only when macOS has already allowed this server to control it. \
            VMs outside the allow-list are never listed.

            Returns JSON: utm_installed; utm_running; automation (granted, denied, not_determined \
            when macOS has not been asked yet, or unknown while UTM is not running); run_as; \
            configuration_error (null unless the server's settings cannot be used); machines, one \
            object per allowed VM in the order of the settings. A VM UTM holds once has name, id, \
            backend (qemu or apple) and status (stopped, starting, started, pausing, paused, \
            resuming or stopping). Any other row has only name and status: missing when UTM holds \
            no VM of that name, ambiguous when it holds more than one, unknown when UTM was not \
            asked, which says nothing about the VM.
            """,
        inputSchema: schema([:], required: []),
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .read, on: "virtual machine")

    static let start = Tool(
        name: "utm_start_vm", title: "Start a virtual machine",
        description: """
            Starts a stopped virtual machine, or resumes a suspended one, in the running UTM. The \
            VM boots from its disks as they are and keeps what it writes; it is not a disposable \
            run. It returns once UTM shows the VM starting or started, which is before its \
            operating system has finished booting, and reads that state for up to \(settleSeconds) \
            seconds before saying it did not settle.

            Returns a sentence saying what was asked, then JSON: name, id, backend (qemu or apple) and status \
            (stopped, starting, started, pausing, paused, resuming or stopping) as read after the start, \
            null when UTM still showed the old state.

            Refuses while UTM is not running.
            """,
        inputSchema: schema(["vm": machine], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
        effect: .update, on: "virtual machine")

    static let stop = Tool(
        name: "utm_stop_vm", title: "Ask a virtual machine to shut down",
        description: """
            Asks the guest operating system of a running virtual machine to shut down, as its \
            power button would. Nothing is forced: the guest shuts down in its own time, \
            closing its programs as it normally does, or ignores the request. It reads the state \
            for up to \(settleSeconds) seconds after the request.

            Returns a sentence saying what was asked, then JSON: name, id, backend (qemu or apple) and status \
            (stopped, starting, started, pausing, paused, resuming or stopping) as read after the request; \
            started with a notice means the guest had not begun shutting down yet.

            Refuses a VM that is not running (UTM's own error), and while UTM is not running.
            """,
        inputSchema: schema(["vm": machine], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .update, on: "virtual machine")

    static let ipAddresses = Tool(
        name: "utm_get_ip_addresses", title: "IP addresses of a virtual machine",
        description: """
            Reads the IP addresses of a running virtual machine's network interfaces, loopback \
            excluded: for a QEMU VM from the QEMU guest agent inside it, for an Apple VM from \
            this Mac's ARP table.

            Returns JSON: name, id and addresses, IPv4 before IPv6, as UTM orders them. An empty \
            list means the guest reported none, not that it has no network.

            Refuses a VM that is not running, a QEMU VM whose guest agent is not running (UTM's \
            own errors), and while UTM is not running.
            """,
        inputSchema: schema(["vm": machine], required: ["vm"]),
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .read, on: "virtual machine")

    static let runCommand = Tool(
        name: "utm_run_command", title: "Run a command in a virtual machine",
        description: """
            Runs one shell command inside a running QEMU virtual machine through the QEMU guest \
            agent: runuser starts bash -lc with the command as the guest account set in this \
            server's settings (run_as in utm_status), in the guest agent's working directory \
            (/ when systemd runs the agent, as on Debian). The command is \
            stopped after timeout_seconds with SIGTERM, and with SIGKILL \(killAfterSeconds) \
            seconds later; it then exits with code 124 or 137. It can change whatever that \
            account may change inside the guest and reach whatever the guest's network \
            allows, and nothing it does can be undone from here. It never touches this Mac. \
            The command's text and output are not written to this server's log.

            \(outputFormat) Waits up to \(longestWaitSeconds) seconds for the command to \
            finish; a command still running then is returned with state running, its pid and \
            no output. The output of a finished command is kept in this server's memory.

            Refuses without confirm=true, a machine whose name is not expected_name, a VM that is \
            not running, an Apple VM, a guest whose agent is not running (UTM's own errors), and \
            while UTM is not running.
            """,
        inputSchema: schema(
            [
                "vm": machine, "expected_name": expectedName, "confirm": confirm,
                "command": [
                    "type": "string", "maxLength": .int(longestCommand),
                    "description": "The shell command, as typed at a bash prompt. At most \(longestCommand) characters.",
                ],
                "timeout_seconds": [
                    "type": "integer", "minimum": .int(commandSecondsRange.lowerBound),
                    "maximum": .int(commandSecondsRange.upperBound), "default": .int(defaultCommandSeconds),
                    "description": """
                        Seconds the command may run in the guest before it is stopped, \
                        \(commandSecondsRange.lowerBound)–\(commandSecondsRange.upperBound). \
                        Default \(defaultCommandSeconds).
                        """,
                ],
            ].merging(window) { first, _ in first }, required: ["vm", "expected_name", "confirm", "command"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: true),
        effect: .run, on: "virtual machine")

    static let commandResult = Tool(
        name: "utm_get_command_result", title: "Result of a command",
        description: """
            Reads the state and output of a command started by utm_run_command, from the \
            guest agent when UTM runs, otherwise from this server's memory. The guest agent \
            reports a finished command once and then forgets it, so the first read of a \
            finished command moves its result into this server's memory, which keeps the last \
            \(resultsKept) finished results, up to \(longestKeptOutput) characters of output \
            each, until the server restarts. Nothing else changes in the guest.

            \(outputFormat)

            Refuses a pid that neither this server nor the guest agent knows.
            """,
        inputSchema: schema(
            [
                "vm": machine,
                "pid": [
                    "type": "integer", "minimum": .int(processIDRange.lowerBound),
                    "maximum": .int(processIDRange.upperBound),
                    "description": "The pid utm_run_command returned for the command.",
                ],
            ].merging(window) { first, _ in first }, required: ["vm", "pid"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .update, on: "command")

    static let listSnapshots = Tool(
        name: "utm_list_snapshots", title: "List snapshots",
        description: """
            Lists the snapshots UTM holds for a virtual machine. Never launches UTM.

            Returns JSON rows, oldest first (by created, then id): id, name, created (ISO 8601 \
            with this Mac's UTC offset), size_mib (rounded to whole mebibytes), \
            includes_running_state (true when restoring resumes a running machine rather than \
            booting it), data_missing (true when its data is gone). \(defaultSnapshotLimit) rows \
            a page by default, at most \(snapshotLimitRange.upperBound).

            Refuses while UTM is not running.
            """,
        inputSchema: schema(
            [
                "vm": machine,
                "limit": [
                    "type": "integer", "minimum": .int(snapshotLimitRange.lowerBound),
                    "maximum": .int(snapshotLimitRange.upperBound), "default": .int(defaultSnapshotLimit),
                    "description": "Rows per page, \(snapshotLimitRange.lowerBound)–\(snapshotLimitRange.upperBound). Default \(defaultSnapshotLimit).",
                ],
                "offset": [
                    "type": "integer", "minimum": .int(offsetRange.lowerBound),
                    "maximum": .int(offsetRange.upperBound), "default": 0,
                    "description": "Rows to skip. Default 0.",
                ],
            ], required: ["vm"]),
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .read, on: "snapshot")

    static let createSnapshot = Tool(
        name: "utm_create_snapshot", title: "Create a snapshot",
        description: """
            Saves the current state of a virtual machine as a new snapshot in the running UTM. A \
            running QEMU VM is saved with its running state, which UTM may do by pausing it for a \
            moment; otherwise only its disks are. The snapshot uses disk space on this Mac and \
            stays until it is deleted in UTM; this server cannot delete one.

            Returns a sentence saying what was saved, then JSON: vm, and the id and name of the new \
            snapshot. UTM appends a number to a name already in use.

            Refuses when the VM's backend cannot snapshot it in its current state, or it has \
            no drive (UTM's own errors), and while UTM is not running.
            """,
        inputSchema: schema(
            [
                "vm": machine,
                "name": [
                    "type": "string", "maxLength": .int(longestSnapshotName),
                    "description": """
                        Name for the snapshot, at most \(longestSnapshotName) characters, no \
                        line breaks or other control characters. Omitted: UTM makes one up.
                        """,
                ],
            ], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
        effect: .create, on: "snapshot")

    static let restoreSnapshot = Tool(
        name: "utm_restore_snapshot", title: "Restore a snapshot",
        description: """
            Replaces a virtual machine's current state with one of its snapshots in the running \
            UTM. Everything the VM's disks gained since that snapshot is lost unless another \
            snapshot holds it, and this cannot be undone. A running VM continues from the \
            snapshot; a stopped one starts from it next time. The snapshot itself is kept.

            Returns a sentence saying what was asked, then JSON: vm, snapshot (its id), snapshot_name, and \
            the VM's status (stopped, starting, started, pausing, paused, resuming or stopping) as read \
            right after the restore, which UTM may not have changed yet.

            Refuses without confirm=true, a machine whose name is not expected_name, a snapshot id \
            the VM does not hold, a snapshot whose data is missing, a restore the VM's backend \
            cannot do while the VM runs (UTM's own errors), and while UTM is not running.
            """,
        inputSchema: schema(
            [
                "vm": machine, "expected_name": expectedName, "confirm": confirm,
                "snapshot": [
                    "type": "string",
                    "description": "The snapshot's id, as utm_list_snapshots gives it. A name is not accepted: two snapshots can have the same name, and only the id tells them apart.",
                ],
            ], required: ["vm", "expected_name", "confirm", "snapshot"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false),
        effect: .delete, on: "virtual machine")
}
