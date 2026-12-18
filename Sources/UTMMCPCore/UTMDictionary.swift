import Foundation

public struct CommandTerm: Sendable {
    public let name: String
    public let eventClass: Code
    public let eventID: Code
    public let parameters: [String: Code]

    init(_ name: String, _ eventClass: Code, _ eventID: Code, parameters: [String: Code] = [:]) {
        self.name = name
        self.eventClass = eventClass
        self.eventID = eventID
        self.parameters = parameters
    }

    public func parameter(_ parameterName: String) -> Code {
        guard let code = parameters[parameterName] else {
            preconditionFailure("the command '\(name)' has no parameter '\(parameterName)'")
        }
        return code
    }

    public func event(direct: EventValue? = nil, _ fields: [(String, EventValue)] = []) -> ScriptEvent {
        ScriptEvent(eventClass, eventID, direct: direct, fields.map { RecordField(parameter($0.0), $0.1) })
    }
}

public struct PropertyTerm: Sendable {

    public enum Kind: Sendable, Equatable {
        case text
        case integer
        case real
        case boolean
        case date
        case enumeration(String)
    }

    public let owner: String
    public let name: String
    public let code: Code
    public let kind: Kind

    init(_ owner: String, _ name: String, _ code: Code, _ kind: Kind) {
        self.owner = owner
        self.name = name
        self.code = code
        self.kind = kind
    }
}

public enum UTMTerms {

    static let application = Code("capp")
    static let machine = Code("UTMv")
    static let snapshot = Code("SnAp")
    static let guestProcess = Code("GuPr")

    static let classes: [(name: String, code: Code)] = [
        ("application", application), ("virtual machine", machine), ("snapshot", snapshot),
        ("guest process", guestProcess),
    ]

    static let elementTerms: [(owner: String, element: String)] = [
        ("application", "virtual machine"), ("virtual machine", "snapshot"),
        ("virtual machine", "guest process"),
    ]

    static let accessGroup = "com.utmapp.UTM.vm-access"

    static let machineID = PropertyTerm("virtual machine", "id", "ID  ", .text)
    static let machineName = PropertyTerm("virtual machine", "name", "pnam", .text)
    static let machineBackend = PropertyTerm("virtual machine", "backend", "BaKe", .enumeration("backend"))
    static let machineStatus = PropertyTerm("virtual machine", "status", "StUs", .enumeration("status"))
    static let snapshotID = PropertyTerm("snapshot", "id", "ID  ", .text)
    static let snapshotName = PropertyTerm("snapshot", "name", "pnam", .text)
    static let snapshotCreated = PropertyTerm("snapshot", "creation date", "ascd", .date)
    static let snapshotSize = PropertyTerm("snapshot", "size", "SnSz", .real)
    static let snapshotRunningState = PropertyTerm("snapshot", "includes running state", "SnRs", .boolean)
    static let snapshotDataMissing = PropertyTerm("snapshot", "data missing", "SnDm", .boolean)
    static let processID = PropertyTerm("guest process", "id", "ID  ", .integer)

    static let propertyTerms: [PropertyTerm] = [
        machineID, machineName, machineBackend, machineStatus, snapshotID, snapshotName, snapshotCreated,
        snapshotSize, snapshotRunningState, snapshotDataMissing, processID,
    ]

    enum Commands {
        static let get = CommandTerm("get", "core", "getd")
        static let start = CommandTerm("start", "UTMv", "star")
        static let stop = CommandTerm("stop", "UTMv", "stop", parameters: ["by": "StBy"])
        static let createSnapshot = CommandTerm("create snapshot", "UTMv", "crsn", parameters: ["named": "SnNm"])
        static let restore = CommandTerm("restore", "UTMv", "rssn")
        static let execute = CommandTerm(
            "execute", "UTMg", "ExEc", parameters: ["at": "ExPt", "with arguments": "ExAg", "output capturing": "ExOc"])
        static let queryIP = CommandTerm("query ip", "UTMg", "IpAd")
        static let getResult = CommandTerm("get result", "GuPr", "GeRs")

        static let all = [get, start, stop, createSnapshot, restore, execute, queryIP, getResult]
    }

    enum StopMethod {
        static let request = Code("ReQu")
    }

    static let backendNames: [Code: String] = [
        Code("ApPl"): "apple", Code("QeMu"): "qemu", Code("UnAv"): "unavailable",
    ]

    static let statusNames: [Code: String] = [
        Code("StSa"): "stopped", Code("StSb"): "starting", Code("StSc"): "started", Code("StSd"): "pausing",
        Code("StSe"): "paused", Code("StSf"): "resuming", Code("StSg"): "stopping",
    ]

    enum ResultFields {
        static let exited = Code("ExTd")
        static let exitCode = Code("ExCd")
        static let signalCode = Code("SiCd")
        static let outputData = Code("OuDa")
        static let errorData = Code("ErDa")
    }
}
