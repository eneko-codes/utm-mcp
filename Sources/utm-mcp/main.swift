import Foundation
import UTMMCPCore

await UTMMCPServer.run(arguments: Array(CommandLine.arguments.dropFirst()))
