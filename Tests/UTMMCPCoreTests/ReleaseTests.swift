import Foundation
import Testing

@testable import UTMMCPCore

@Suite("What the package says about itself")
struct ReleaseTests {

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func read(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appending(path: path), encoding: .utf8)
    }

    private func property(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appending(path: path))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    private func manifest() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.root.appending(path: "extension/manifest.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("The manifest, the server and Info.plist carry the same version and name")
    func versions() throws {
        let manifest = try manifest()
        #expect(manifest["version"] as? String == UTMMCPServer.version)
        #expect(manifest["name"] as? String == UTMMCPServer.name)
        let plist = try property("Resources/Info.plist")
        #expect(plist["CFBundleShortVersionString"] as? String == UTMMCPServer.version)
        #expect(plist["CFBundleName"] as? String == UTMMCPServer.name)
        #expect(plist["CFBundleIdentifier"] as? String == "codes.eneko.\(UTMMCPServer.name)")
    }

    @Test("The manifest lists exactly the tools the server offers, and an icon")
    func manifestTools() throws {
        let manifest = try manifest()
        let listed = try #require(manifest["tools"] as? [[String: Any]]).compactMap { $0["name"] as? String }
        #expect(listed == ToolCatalog.all().map(\.name))
        #expect(manifest["icon"] as? String == "icon.png")
    }

    @Test("The App Sandbox holds, and UTM is the one application that may be scripted, through the access group of its dictionary")
    func entitlements() throws {
        let granted = try property("Resources/entitlements.plist")
        #expect(granted["com.apple.security.app-sandbox"] as? Bool == true)
        let targets = try #require(granted["com.apple.security.scripting-targets"] as? [String: [String]])
        #expect(targets == ["com.utmapp.UTM": [UTMTerms.accessGroup]])
        #expect(SystemUTMConnection.bundleIdentifier == "com.utmapp.UTM")
        #expect(granted["com.apple.security.temporary-exception.apple-events"] == nil)
        #expect(granted["com.apple.security.automation.apple-events"] == nil)
        #expect(granted["com.apple.security.files.downloads.read-write"] == nil)
        #expect(
            granted["com.apple.security.temporary-exception.files.home-relative-path.read-write"] as? [String]
                == ["/Library/Logs/codes.eneko.mcp/"])
        #expect(Set(granted.keys) == [
            "com.apple.security.app-sandbox", "com.apple.security.scripting-targets",
            "com.apple.security.temporary-exception.files.home-relative-path.read-write",
        ])
    }

    @Test("The Info.plist asks for Automation with a reason, and for nothing else")
    func usage() throws {
        let plist = try property("Resources/Info.plist")
        #expect((plist["NSAppleEventsUsageDescription"] as? String)?.isEmpty == false)
        #expect(plist.keys.filter { $0.hasSuffix("UsageDescription") } == ["NSAppleEventsUsageDescription"])
    }

    @Test("Packing checks the sandbox, the tools and that no script is used, and takes the icon of UTM")
    func packing() throws {
        let script = try read("scripts/pack.sh")
        #expect(script.contains("check-no-scripting-bridge.sh"))
        #expect(script.contains("check-sandbox.sh"))
        #expect(script.contains("check-tools.sh"))
        #expect(script.contains(#"APPLICATION="/Applications/UTM.app""#))
        #expect(script.contains("prepare-icon.sh\" Resources/icon.png extension/icon.png \"$APPLICATION\""))
        #expect(script.contains("--entitlements"))
    }

    @Test("The package declares no third-party dependency and targets macOS 27")
    func package() throws {
        let text = try read("Package.swift")
        #expect(!text.contains(".package("))
        #expect(text.contains(".macOS(\"27.0\")"))
    }

    @Test("The continuous integration runs on the Xcode 27.2 image in every job")
    func continuousIntegration() throws {
        let workflow = try read(".github/workflows/ci.yml")
        #expect(workflow.components(separatedBy: "runs-on: xcode-27").count == 2)
        #expect(workflow.components(separatedBy: "xcode-select -s /Applications/Xcode_27.2.app").count == 2)
    }

    @Test("The instructions and every description are within the limits")
    func lengths() {
        #expect(ToolStandard.overlongTexts(instructions: UTMMCPServer.instructions, catalog: ToolCatalog.all()).isEmpty)
    }

    @Test("Every tool description has a Returns paragraph, and nothing the model reads names another server")
    func texts() {
        for tool in ToolCatalog.all() {
            let description = tool.description ?? ""
            #expect(description.components(separatedBy: "\n\n").contains { $0.hasPrefix("Returns") }, Comment(rawValue: tool.name))
            #expect(!description.contains("-mcp"), Comment(rawValue: tool.name))
        }
        #expect(!UTMMCPServer.instructions.contains("-mcp"))
    }
}
