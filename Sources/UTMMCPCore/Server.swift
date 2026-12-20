import Foundation

public enum UTMMCPServer {
    public static let name = "utm-mcp"
    public static let version = "2.0.1"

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
            name: name, version: version, catalog: ToolCatalog.all(), tools: tools, log: log)
    }
}
