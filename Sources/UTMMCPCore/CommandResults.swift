import Foundation

public struct FinishedCommand: Sendable, Equatable {
    public var exitCode: Int?
    public var signal: Int?
    public var output: String
    public var totalCharacters: Int

    public var wasCut: Bool { totalCharacters > output.count }

    public init(exitCode: Int?, signal: Int?, output: String, totalCharacters: Int) {
        self.exitCode = exitCode
        self.signal = signal
        self.output = output
        self.totalCharacters = totalCharacters
    }

    public init(_ result: GuestResult, keep limit: Int = ToolCatalog.longestKeptOutput) {
        let standardOutput = String(decoding: result.standardOutput, as: UTF8.self)
        let standardError = String(decoding: result.standardError, as: UTF8.self)
        var output = standardOutput
        if !standardError.isEmpty {
            if !output.isEmpty && !output.hasSuffix("\n") { output += "\n" }
            output += "--- stderr ---\n" + standardError
        }
        let total = output.count
        self.init(
            exitCode: result.exitCode, signal: result.signal,
            output: total > limit ? String(output.prefix(limit)) : output, totalCharacters: total)
    }
}

public actor CommandResults {
    struct Key: Hashable {
        var machine: String
        var processID: Int
    }

    private var entries: [Key: FinishedCommand] = [:]
    private var order: [Key] = []
    private let capacity: Int

    public init(capacity: Int = ToolCatalog.resultsKept) {
        self.capacity = capacity
    }

    func store(_ command: FinishedCommand, machine: String, processID: Int) {
        let key = Key(machine: machine, processID: processID)
        order.removeAll { $0 == key }
        order.append(key)
        entries[key] = command
        while order.count > capacity {
            entries[order.removeFirst()] = nil
        }
    }

    func command(machine: String, processID: Int) -> FinishedCommand? {
        entries[Key(machine: machine, processID: processID)]
    }
}
