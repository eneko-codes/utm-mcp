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

    @Test("Packing checks the sandbox, the tools and that no script is used")
    func packing() throws {
        let script = try read("scripts/pack.sh")
        #expect(script.contains("check-no-scripting-bridge.sh"))
        #expect(script.contains("check-sandbox.sh"))
        #expect(script.contains("check-tools.sh"))
        #expect(script.contains("--entitlements"))
    }

    @Test("The package declares no third-party dependency")
    func package() throws {
        let text = try read("Package.swift")
        #expect(!text.contains(".package("))
    }
}
