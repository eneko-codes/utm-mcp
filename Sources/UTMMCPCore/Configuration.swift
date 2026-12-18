import Foundation

public struct Configuration: Sendable, Equatable {
    public var machines: [String]

    public var runAs: String

    public static let defaultRunAs = "agent"

    public static let mostMachines = 10

    public static let longestMachineName = 100

    public init(machines: [String], runAs: String = defaultRunAs) {
        self.machines = machines
        self.runAs = runAs
    }

    public static func parse(_ arguments: [String]) throws(ConfigurationError) -> Configuration {
        var machines: [String] = []
        var runAs: String?
        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            guard flag == "--vms" || flag == "--run-as" else {
                throw .unknownOption(ToolStandard.echo(flag))
            }
            guard index + 1 < arguments.count else { throw .missingValue(flag) }
            let value = arguments[index + 1]
            index += 2
            if value.hasPrefix("${user_config.") { continue }
            if flag == "--vms" {
                for part in value.split(separator: ",") {
                    let name = part.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { continue }
                    try checkMachineName(name)
                    if !machines.contains(name) { machines.append(name) }
                }
            } else {
                runAs = value.trimmingCharacters(in: .whitespaces)
            }
        }
        guard !machines.isEmpty else { throw .noMachines }
        guard machines.count <= mostMachines else { throw .tooManyMachines(machines.count) }
        let account = runAs ?? defaultRunAs
        guard isAccountName(account) else { throw .badAccount(ToolStandard.echo(account)) }
        return Configuration(machines: machines, runAs: account)
    }

    private static func checkMachineName(_ name: String) throws(ConfigurationError) {
        guard name.count <= longestMachineName,
            !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else { throw .badMachineName(ToolStandard.echo(name)) }
    }

    static func isAccountName(_ name: String) -> Bool {
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first, scalars.count <= 32 else { return false }
        func isLower(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 97 && scalar.value <= 122 }
        func isDigit(_ scalar: Unicode.Scalar) -> Bool { scalar.value >= 48 && scalar.value <= 57 }
        guard isLower(first) || first == "_" else { return false }
        return scalars.dropFirst().allSatisfy { isLower($0) || isDigit($0) || $0 == "_" || $0 == "-" }
    }
}

public enum ConfigurationError: Error, Equatable, Sendable {
    case unknownOption(String)
    case missingValue(String)
    case noMachines
    case tooManyMachines(Int)
    case badMachineName(String)
    case badAccount(String)

    public var message: String {
        let fix = "Fix it in the client's settings for this server, then restart the server."
        switch self {
        case .unknownOption(let option):
            return "The server was started with the unknown option '\(option)'. It takes --vms and --run-as. \(fix)"
        case .missingValue(let option):
            return "The server was started with \(option) and no value after it. \(fix)"
        case .noMachines:
            return "No virtual machine is allowed: --vms names none. \(fix)"
        case .tooManyMachines(let count):
            return "--vms names \(count) virtual machines and at most \(Configuration.mostMachines) are allowed. \(fix)"
        case .badMachineName(let name):
            return "--vms holds '\(name)', which is longer than \(Configuration.longestMachineName) characters or holds a control character. \(fix)"
        case .badAccount(let name):
            return "--run-as '\(name)' is not an account name: a lower-case letter or underscore, then up to 31 lower-case letters, digits, underscores or hyphens. \(fix)"
        }
    }
}
