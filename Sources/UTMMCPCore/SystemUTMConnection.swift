import AppKit
import CoreServices
import Foundation

public struct SystemUTMConnection: UTMConnection {
    public static let bundleIdentifier = "com.utmapp.UTM"

    public init() {}

    public func isInstalled() -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleIdentifier) != nil
    }

    public func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier).isEmpty
    }

    public func consent() -> AutomationConsent {
        guard isRunning() else { return .unknown }
        var target = AEAddressDesc()
        let identifier = Data(Self.bundleIdentifier.utf8)
        let created = identifier.withUnsafeBytes { bytes in
            AECreateDesc(DescType(typeApplicationBundleID), bytes.baseAddress, bytes.count, &target)
        }
        guard created == noErr else { return .unknown }
        defer { AEDisposeDesc(&target) }
        switch AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        default: return .unknown
        }
    }

    public func send(_ event: ScriptEvent, timeout: Duration) async throws -> EventValue {
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try Self.deliver(event, timeoutSeconds: seconds) })
            }
        }
    }

    static func deliver(_ event: ScriptEvent, timeoutSeconds: Double) throws -> EventValue {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty else {
            throw EventFailure(number: EventFailure.notRunning, message: nil)
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        let message = Descriptors.event(for: event, target: target)
        let reply: NSAppleEventDescriptor
        do {
            reply = try message.sendEvent(options: .defaultOptions, timeout: timeoutSeconds)
        } catch {
            throw EventFailure(number: (error as NSError).code, message: nil)
        }
        if let number = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, number != 0 {
            let text = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorString))?.stringValue
            throw EventFailure(number: Int(number), message: text)
        }
        guard let result = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return .missing }
        return Descriptors.value(of: result)
    }
}
