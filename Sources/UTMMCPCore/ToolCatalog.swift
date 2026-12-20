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
        "type": "string", "description": "Name of the virtual machine.",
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
            "default": 0, "description": "Characters of the output to skip.",
        ],
        "max_characters": [
            "type": "integer", "minimum": .int(maxCharactersRange.lowerBound),
            "maximum": .int(maxCharactersRange.upperBound), "default": .int(defaultMaxCharacters),
            "description": "Most characters of output to return.",
        ],
    ]

    private static let expectedName: Value = [
        "type": "string", "description": "The name the virtual machine has now.",
    ]

    private static let confirm: Value = [
        "type": "boolean", "default": false, "description": "Acknowledges that the call acts.",
    ]

    public static func all() -> [Tool] {
        [status, start, stop, ipAddresses, runCommand, commandResult, listSnapshots, createSnapshot, restoreSnapshot]
    }

    static let status = Tool(
        name: "utm_status", title: "UTM status",
        description: "Reports whether UTM is running and which allowed virtual machines it holds, with their state.",
        inputSchema: schema([:], required: []),
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .read, on: "virtual machine")

    static let start = Tool(
        name: "utm_start_vm", title: "Start a virtual machine",
        description: "Starts a stopped virtual machine, or resumes a suspended one, in UTM.",
        inputSchema: schema(["vm": machine], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
        effect: .update, on: "virtual machine")

    static let stop = Tool(
        name: "utm_stop_vm", title: "Ask a virtual machine to shut down",
        description: "Asks the guest operating system of a running virtual machine to shut down.",
        inputSchema: schema(["vm": machine], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .update, on: "virtual machine")

    static let ipAddresses = Tool(
        name: "utm_get_ip_addresses", title: "IP addresses of a virtual machine",
        description: "Reads the IP addresses of the network interfaces of a running virtual machine.",
        inputSchema: schema(["vm": machine], required: ["vm"]),
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .read, on: "virtual machine")

    static let runCommand = Tool(
        name: "utm_run_command", title: "Run a command in a virtual machine",
        description: "Runs one shell command inside a running QEMU virtual machine as the guest account set for this server.",
        inputSchema: schema(
            [
                "vm": machine, "expected_name": expectedName, "confirm": confirm,
                "command": [
                    "type": "string", "maxLength": .int(longestCommand),
                    "description": "The shell command, as typed at a bash prompt.",
                ],
                "timeout_seconds": [
                    "type": "integer", "minimum": .int(commandSecondsRange.lowerBound),
                    "maximum": .int(commandSecondsRange.upperBound), "default": .int(defaultCommandSeconds),
                    "description": "Seconds the command may run in the guest before it is stopped.",
                ],
            ].merging(window) { first, _ in first }, required: ["vm", "expected_name", "confirm", "command"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: true),
        effect: .run, on: "virtual machine")

    static let commandResult = Tool(
        name: "utm_get_command_result", title: "Result of a command",
        description: "Reads the state and output of a command run earlier inside a virtual machine.",
        inputSchema: schema(
            [
                "vm": machine,
                "pid": [
                    "type": "integer", "minimum": .int(processIDRange.lowerBound),
                    "maximum": .int(processIDRange.upperBound),
                    "description": "Process ID of the command in the guest.",
                ],
            ].merging(window) { first, _ in first }, required: ["vm", "pid"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .update, on: "command")

    static let listSnapshots = Tool(
        name: "utm_list_snapshots", title: "List snapshots",
        description: "Lists the snapshots UTM holds for a virtual machine.",
        inputSchema: schema(
            [
                "vm": machine,
                "limit": [
                    "type": "integer", "minimum": .int(snapshotLimitRange.lowerBound),
                    "maximum": .int(snapshotLimitRange.upperBound), "default": .int(defaultSnapshotLimit),
                    "description": "Snapshots to list.",
                ],
                "offset": [
                    "type": "integer", "minimum": .int(offsetRange.lowerBound),
                    "maximum": .int(offsetRange.upperBound), "default": 0,
                    "description": "Snapshots to skip.",
                ],
            ], required: ["vm"]),
        annotations: .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false),
        effect: .read, on: "snapshot")

    static let createSnapshot = Tool(
        name: "utm_create_snapshot", title: "Create a snapshot",
        description: "Saves the current state of a virtual machine as a new snapshot in UTM.",
        inputSchema: schema(
            [
                "vm": machine,
                "name": [
                    "type": "string", "maxLength": .int(longestSnapshotName),
                    "description": "Name for the snapshot; omitted, UTM makes one up.",
                ],
            ], required: ["vm"]),
        annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: false),
        effect: .create, on: "snapshot")

    static let restoreSnapshot = Tool(
        name: "utm_restore_snapshot", title: "Restore a snapshot",
        description: "Replaces the current state of a virtual machine with one of its snapshots in UTM.",
        inputSchema: schema(
            [
                "vm": machine, "expected_name": expectedName, "confirm": confirm,
                "snapshot": [
                    "type": "string", "description": "ID of the snapshot to restore.",
                ],
            ], required: ["vm", "expected_name", "confirm", "snapshot"]),
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false),
        effect: .delete, on: "virtual machine")
}
