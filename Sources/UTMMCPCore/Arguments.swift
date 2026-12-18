import Foundation

public final class Arguments {
    private let values: [String: Value]

    public private(set) var notices: [String] = []

    public init(_ values: [String: Value]?) {
        self.values = values ?? [:]
    }

    private func given(_ name: String) -> Value? {
        guard let raw = values[name], !raw.isNull else { return nil }
        return raw
    }

    public func check(against allowed: [String], tool: String) throws(ToolError) {
        for name in values.keys.sorted() where !allowed.contains(name) {
            throw .unknownArgument(name: name, tool: tool, allowed: allowed.sorted())
        }
    }

    public func optionalText(_ name: String) throws(ToolError) -> String? {
        guard let raw = given(name) else { return nil }
        guard let text = raw.stringValue else {
            throw .badArgument(name: name, reason: "text was expected.")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    public func bool(_ name: String, default fallback: Bool) throws(ToolError) -> Bool {
        guard let raw = given(name) else { return fallback }
        guard let flag = raw.boolValue else {
            throw .badArgument(name: name, reason: "true or false was expected.")
        }
        return flag
    }

    public func requiredText(_ name: String) throws(ToolError) -> String {
        guard given(name) != nil else { throw .missingArgument(name) }
        guard let text = try optionalText(name) else {
            throw .badArgument(name: name, reason: "it is empty.")
        }
        return text
    }

    public func requiredIdentifier(_ name: String, in range: ClosedRange<Int>) throws(ToolError) -> Int {
        guard let raw = given(name) else { throw .missingArgument(name) }
        guard let number = raw.intValue else {
            throw .badArgument(name: name, reason: "a whole number was expected.")
        }
        guard range.contains(number) else {
            throw .badArgument(name: name, reason: "\(number) is outside \(range.lowerBound)–\(range.upperBound).")
        }
        return number
    }

    public func int(_ name: String, default fallback: Int, in range: ClosedRange<Int>) throws(ToolError) -> Int {
        guard let raw = given(name) else { return fallback }
        guard let number = raw.intValue else {
            throw .badArgument(name: name, reason: "a whole number was expected.")
        }
        return ToolStandard.clamp(number, to: range, argument: name, notices: &notices)
    }

    public func page() throws(ToolError) -> (limit: Int, offset: Int) {
        (
            try int("limit", default: ToolCatalog.defaultSnapshotLimit, in: ToolCatalog.snapshotLimitRange),
            try int("offset", default: 0, in: ToolCatalog.offsetRange)
        )
    }

    public func window() throws(ToolError) -> (characterOffset: Int, maxCharacters: Int) {
        (
            try int("character_offset", default: 0, in: ToolCatalog.offsetRange),
            try int("max_characters", default: ToolCatalog.defaultMaxCharacters, in: ToolCatalog.maxCharactersRange)
        )
    }
}
