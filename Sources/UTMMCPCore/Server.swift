import Foundation

public enum UTMMCPServer {
    public static let name = "utm-mcp"
    public static let version = "1.0.0"

    public static let instructions = """
        Controls the UTM virtual machines on this Mac that the person who installed this server allowed, through UTM's own Apple events. UTM must be running: this server never launches it. Every other VM is invisible here: it is never listed and cannot be named.

        A VM is named by its name exactly as utm_status lists it, with its id beside it. Running a command and restoring a snapshot need expected_name, the name the VM has now, and confirm=true. A command's text and output are never logged.

        Commands run through the QEMU guest agent over a virtual serial line, as the guest account in run_as, so they work in a VM no network reaches. The guest agent must be installed and running in the guest.

        Command output and snapshot lists come in windows and pages; each result says in its first lines what it left out and what to pass for the rest. A number outside its range is moved and the result says which value was used. utm_run_command waits up to \(ToolCatalog.longestWaitSeconds) seconds and then returns the pid of a command still running. Any call not answered within \(ToolCatalog.callSeconds) seconds is abandoned, and a change it asked for may still happen: check before repeating it.

        This server cannot delete a VM or a snapshot, change a VM's settings, copy files, or force a VM off. Restoring a snapshot discards what the VM did since, and cannot be undone.
        """

    public static func run(arguments: [String]) async {
        Diagnostics.started(version: version)
        let configuration: Result<Configuration, ConfigurationError>
        do throws(ConfigurationError) {
            configuration = .success(try Configuration.parse(arguments))
        } catch {
            configuration = .failure(error)
        }
        await serveStandardStreams(
            handler: handler(
                tools: UTMTools(controller: EventUTMController(), configuration: configuration),
                log: CallLog(server: name).append))
    }

    public static func handler(tools: UTMTools, log: @escaping @Sendable (String) -> Void) -> MCPHandler {
        MCPHandler(
            name: name, version: version, instructions: instructions, catalog: ToolCatalog.all(), tools: tools,
            log: log)
    }
}
