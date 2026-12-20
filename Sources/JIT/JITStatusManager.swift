import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Live StikJIT / CS_DEBUGGED status manager for sideloaded iOS execution.
@MainActor
@Observable
public final class JITStatusManager {
    public enum Status: Equatable, Sendable {
        case enabled
        case waitingForStikJIT
        case missingEntitlement
        case unsupportedPlatform
    }

    public enum JITError: LocalizedError, Sendable {
        case jitNotEnabled
        case missingGetTaskAllow

        public var errorDescription: String? {
            switch self {
            case .jitNotEnabled:
                return "StikJIT is not attached (CS_DEBUGGED=0). Tap 'Enable via StikJIT' before launching guest Mach-O binaries."
            case .missingGetTaskAllow:
                return "Binary was signed without get-task-allow. Re-sign with a Development certificate via SideStore or AltStore."
            }
        }
    }

    public private(set) var status: Status = .waitingForStikJIT
    public private(set) var rawFlags: UInt32 = 0
    public private(set) var hasGetTaskAllow: Bool = false
    public private(set) var wxWriteProtectSupported: Bool = false
    public private(set) var lastChecked: Date = .now

    public var isJITEnabled: Bool { status == .enabled }

    public var formattedFlagsHex: String {
        String(format: "0x%08X", rawFlags)
    }

    public init() {
        refresh()
    }

    @discardableResult
    public func refresh() -> Status {
        let info = mc_jit_query_status()
        rawFlags = info.raw_flags
        hasGetTaskAllow = info.has_get_task_allow
        wxWriteProtectSupported = info.wx_write_protect_supported
        lastChecked = .now

        if !info.supported {
            status = .unsupportedPlatform
        } else if info.is_debugged {
            status = .enabled
        } else if !info.has_get_task_allow && info.raw_flags != 0 {
            status = .missingEntitlement
        } else {
            status = .waitingForStikJIT
        }
        return status
    }

    /// Guard to call right before mapping executable guest Mach-O segments.
    public func requireJIT() throws {
        refresh()
        switch status {
        case .enabled:
            return
        case .missingEntitlement:
            throw JITError.missingGetTaskAllow
        case .waitingForStikJIT, .unsupportedPlatform:
            throw JITError.jitNotEnabled
        }
    }

    /// Build the StikJIT deep link targeting this app's bundle identifier.
    public func stikJITLaunchURL(bundleID: String = Bundle.main.bundleIdentifier ?? "dev.hashem.MachContainer") -> URL? {
        var components = URLComponents()
        components.scheme = "stikjit"
        components.host = "enable-jit"
        components.queryItems = [URLQueryItem(name: "bundle-id", value: bundleID)]
        return components.url
    }

    /// Trigger StikJIT on iOS to attach debugserver and flip CS_DEBUGGED.
    public func requestStikJITActivation() async -> Bool {
        #if canImport(UIKit)
        guard let url = stikJITLaunchURL() else { return false }
        let opened = await UIApplication.shared.open(url)
        if opened {
            _ = await pollUntilEnabled(timeoutSeconds: 15)
        }
        return isJITEnabled
        #else
        return false
        #endif
    }

    /// Poll csops until StikJIT flips CS_DEBUGGED or timeout expires.
    public func pollUntilEnabled(timeoutSeconds: TimeInterval = 15) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if refresh() == .enabled {
                return true
            }
            try? await Task.sleep(for: .milliseconds(350))
        }
        return refresh() == .enabled
    }
}
