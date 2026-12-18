import Foundation

public protocol UTMController: Sendable {

    func isInstalled() -> Bool
    func isRunning() -> Bool
    func automationConsent() -> AutomationConsent

    func machines() async throws(UTMError) -> MachineListing

    func start(machineID: String) async throws(UTMError)

    func requestStop(machineID: String) async throws(UTMError)

    func ipAddresses(machineID: String) async throws(UTMError) -> [String]

    func execute(machineID: String, program: String, arguments: [String]) async throws(UTMError) -> Int

    func result(machineID: String, processID: Int) async throws(UTMError) -> GuestResult

    func snapshots(machineID: String) async throws(UTMError) -> SnapshotListing

    func createSnapshot(machineID: String, name: String?) async throws(UTMError) -> (id: String, name: String)

    func restoreSnapshot(machineID: String, snapshotID: String) async throws(UTMError)
}

public struct Machine: Sendable, Equatable {
    public var name: String
    public var id: String
    public var backend: String
    public var status: String

    public init(name: String, id: String, backend: String, status: String) {
        self.name = name
        self.id = id
        self.backend = backend
        self.status = status
    }
}

public struct MachineListing: Sendable, Equatable {
    public var machines: [Machine]
    public var unreadable: Int

    public init(machines: [Machine], unreadable: Int = 0) {
        self.machines = machines
        self.unreadable = unreadable
    }
}

public struct GuestResult: Sendable, Equatable {
    public var exited: Bool
    public var exitCode: Int?
    public var signal: Int?
    public var standardOutput: Data
    public var standardError: Data

    public init(exited: Bool, exitCode: Int?, signal: Int?, standardOutput: Data, standardError: Data) {
        self.exited = exited
        self.exitCode = exitCode
        self.signal = signal
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

public struct Snapshot: Sendable, Equatable {
    public var id: String
    public var name: String
    public var created: Date
    public var sizeMiB: Int
    public var includesRunningState: Bool
    public var dataMissing: Bool

    public init(
        id: String, name: String, created: Date, sizeMiB: Int, includesRunningState: Bool, dataMissing: Bool
    ) {
        self.id = id
        self.name = name
        self.created = created
        self.sizeMiB = sizeMiB
        self.includesRunningState = includesRunningState
        self.dataMissing = dataMissing
    }
}

public struct SnapshotListing: Sendable, Equatable {
    public var snapshots: [Snapshot]
    public var unreadable: Int

    public init(snapshots: [Snapshot], unreadable: Int = 0) {
        self.snapshots = snapshots
        self.unreadable = unreadable
    }
}

public enum UTMError: Error, Equatable, Sendable {
    case notAuthorized
    case notRunning
    case noSuchObject
    case timedOut(seconds: Int)
    case readFailed(property: String, number: Int, text: String)
    case refused(number: Int, text: String)
    case unexpectedReply(property: String, found: String)
}
