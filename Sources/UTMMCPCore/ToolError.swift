import Foundation

public enum ToolError: Error, Equatable {
    case configuration(ConfigurationError)
    case missingArgument(String)
    case badArgument(name: String, reason: String)
    case unknownArgument(name: String, tool: String, allowed: [String])
    case unknownTool(String)
    case machineNotAllowed(name: String, allowed: [String])
    case machineMissing(name: String, unreadable: Int)
    case machineAmbiguous(String)
    case confirmationRequired(tool: String, machine: String, effect: String)
    case nameMismatch(machine: String, identifier: String, expected: String)
    case utmNotRunning(tool: String)
    case notAuthorized
    case snapshotNotFound(snapshot: String, machine: String)
    case snapshotDataMissing(snapshot: String, identifier: String, machine: String)
    case processNotFound(processID: Int, machine: String)
    case utm(String)
    case utmReadFailed(property: String, number: Int, text: String)
    case utmUnexpectedReply(property: String, found: String)
    case utmTimedOut(tool: String, seconds: Int)
    case timedOut(tool: String, seconds: Int)

    static let namesListed = 5

    public var objects: [TouchedObject] {
        switch self {
        case .machineMissing(let name, _), .machineAmbiguous(let name):
            return [TouchedObject(name: name)]
        case .confirmationRequired(_, let machine, _):
            return [TouchedObject(name: machine)]
        case .nameMismatch(let machine, let identifier, _):
            return [TouchedObject(name: machine, identifier: identifier)]
        case .snapshotNotFound(_, let machine), .processNotFound(_, let machine):
            return [TouchedObject(name: machine)]
        case .snapshotDataMissing(let snapshot, let identifier, _):
            return [TouchedObject(name: snapshot, identifier: identifier)]
        default:
            return []
        }
    }

    public var message: String {
        switch self {
        case .configuration(let problem):
            return problem.message

        case .missingArgument(let name):
            return "Missing required argument '\(name)'."

        case .badArgument(let name, let reason):
            return "Argument '\(name)' is not valid: \(reason)"

        case .unknownArgument(let name, let tool, let allowed):
            return "'\(ToolStandard.echo(name))' is not an argument of \(tool). "
                + (allowed.isEmpty ? "It takes none." : "It takes: " + allowed.joined(separator: ", ") + ".")

        case .unknownTool(let name):
            return "'\(ToolStandard.echo(name))' is not a tool of this server."

        case .machineNotAllowed(let name, let allowed):
            let listed = allowed.prefix(Self.namesListed).map { "'\($0)'" }.joined(separator: ", ")
            let others = allowed.count - Self.namesListed
            return """
                '\(ToolStandard.echo(name))' is not a virtual machine this server may use. It may use \
                \(listed)\(others > 0 ? " and \(others) others" : ""). Names are matched exactly, \
                capitals and spaces included.
                """

        case .machineMissing(let name, let unreadable):
            let unread =
                unreadable > 0
                ? " \(unreadable) virtual machines of UTM could not be read and may include it." : ""
            return """
                '\(ToolStandard.echo(name))' is allowed, but UTM holds no virtual machine with that name: it was \
                renamed, removed or never created.\(unread) The allow-list is in the client's settings for \
                this server.
                """

        case .machineAmbiguous(let name):
            return """
                UTM holds more than one virtual machine named '\(ToolStandard.echo(name))', so this server cannot tell \
                which is meant. Rename one in UTM.
                """

        case .confirmationRequired(let tool, let machine, let effect):
            return "\(tool) would \(effect) '\(ToolStandard.echo(machine))'. Pass confirm=true to do it; nothing was done."

        case .nameMismatch(let machine, let identifier, let expected):
            return """
                The virtual machine with id \(ToolStandard.echo(identifier)) is named '\(ToolStandard.echo(machine))' \
                now, not '\(ToolStandard.echo(expected))', so nothing was done. Pass \
                expected_name='\(ToolStandard.echo(machine))' if that is the machine meant.
                """

        case .utmNotRunning(let tool):
            return """
                UTM is not running, so \(tool) did nothing. This server never launches it. If the tool \
                workspace_open_application is available, call it with bundleIdentifier \
                \(SystemUTMConnection.bundleIdentifier) and repeat this call; otherwise ask the person to \
                open UTM.
                """

        case .notAuthorized:
            return """
                macOS did not let this server control UTM. Turn on UTM under utm-mcp in System Settings → \
                Privacy & Security → Automation, then repeat the call.
                """

        case .snapshotNotFound(let snapshot, let machine):
            return """
                '\(ToolStandard.echo(machine))' holds no snapshot with id '\(ToolStandard.echo(snapshot))'. Snapshot \
                ids come from utm_list_snapshots; a name is not an id.
                """

        case .snapshotDataMissing(let snapshot, let identifier, let machine):
            return """
                The data behind snapshot '\(ToolStandard.echo(snapshot))' (id \(ToolStandard.echo(identifier))) of \
                '\(ToolStandard.echo(machine))' has gone missing, so it cannot be restored; UTM can only delete it. \
                Nothing was done.
                """

        case .processNotFound(let processID, let machine):
            return """
                Neither this server nor the guest agent of '\(ToolStandard.echo(machine))' knows a command with \
                pid \(processID). This server keeps the results of the last \
                \(ToolCatalog.resultsKept) finished commands it ran, and forgets them when it \
                restarts; the guest agent forgets a command once it has reported it finished, and \
                when the guest restarts.
                """

        case .utm(let text):
            return "UTM refused: \(text)"

        case .utmReadFailed(let property, let number, let text):
            return "UTM did not give the \(property): error \(number)\(text.isEmpty ? "." : ", \(text)")"

        case .utmUnexpectedReply(let property, let found):
            return "UTM answered about \(property) with \(found), which this server cannot read."

        case .utmTimedOut(let tool, let seconds):
            return Self.timeoutMessage(tool: tool, seconds: seconds, waited: "UTM did not answer within \(seconds) seconds")

        case .timedOut(let tool, let seconds):
            return Self.timeoutMessage(tool: tool, seconds: seconds, waited: "The call was abandoned after \(seconds) seconds")
        }
    }

    private static func timeoutMessage(tool: String, seconds: Int, waited: String) -> String {
        switch tool {
        case "utm_run_command":
            return """
                \(waited). The command may have started in the guest, and its pid is unknown. \
                Check its effect with a new command before repeating it.
                """
        case "utm_get_command_result":
            return """
                \(waited). If the command had finished, the guest agent may have reported it \
                and forgotten it before this server kept it, so asking again can find no such \
                pid; check its effect with a new command instead.
                """
        case "utm_start_vm", "utm_stop_vm", "utm_create_snapshot", "utm_restore_snapshot":
            return """
                \(waited). The change may still happen: check with utm_status, \
                utm_list_snapshots or utm_get_command_result before repeating \(tool).
                """
        default:
            return "\(waited). Nothing was changed. Try again; if it repeats, UTM may be busy or stuck."
        }
    }

    static func from(_ error: UTMError, tool: String) -> ToolError {
        switch error {
        case .notAuthorized: return .notAuthorized
        case .notRunning: return .utmNotRunning(tool: tool)
        case .noSuchObject: return .utm("the virtual machine or object asked for no longer exists in UTM.")
        case .timedOut(let seconds): return .utmTimedOut(tool: tool, seconds: seconds)
        case .readFailed(let property, let number, let text):
            return .utmReadFailed(property: property, number: number, text: text)
        case .refused(let number, let text): return .utm(number == 0 ? text : "\(text) (error \(number))")
        case .unexpectedReply(let property, let found): return .utmUnexpectedReply(property: property, found: found)
        }
    }
}
