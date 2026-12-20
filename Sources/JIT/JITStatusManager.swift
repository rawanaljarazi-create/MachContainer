import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Live StikJIT / StikDebug / CS_DEBUGGED status manager for sideloaded iOS execution.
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
                return "StikJIT is not attached (CS_DEBUGGED=0). Tap 'Enable JIT' or attach from StikDebug before launching guest Mach-O binaries."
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
    public private(set) var lastActivationMessage: String?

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
            lastActivationMessage = nil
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

    /// Build the StikJIT / StikDebug deep link targeting this app's bundle identifier and PID.
    public func stikJITLaunchURL(
        scheme: String = "stikjit",
        bundleID: String = Bundle.main.bundleIdentifier ?? "dev.hashem.MachContainer",
        includePID: Bool = true
    ) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "enable-jit"
        var items = [URLQueryItem(name: "bundle-id", value: bundleID)]
        if includePID {
            items.append(URLQueryItem(name: "pid", value: String(getpid())))
        }
        components.queryItems = items
        return components.url
    }

    /// Trigger StikJIT / StikDebug on iOS to attach debugserver and flip CS_DEBUGGED.
    public func requestStikJITActivation() async -> Bool {
        #if canImport(UIKit)
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.hashem.MachContainer"
        let pid = getpid()
        let candidates: [(String, URL)] = [
            ("StikJIT", stikJITLaunchURL(scheme: "stikjit", bundleID: bundleID, includePID: true)),
            ("StikDebug", stikJITLaunchURL(scheme: "stikdebug", bundleID: bundleID, includePID: true)),
            ("StikJIT", stikJITLaunchURL(scheme: "stikjit", bundleID: bundleID, includePID: false)),
            ("StikDebug", stikJITLaunchURL(scheme: "stikdebug", bundleID: bundleID, includePID: false)),
            ("StikJIT", URL(string: "stikjit://")),
            ("StikDebug", URL(string: "stikdebug://"))
        ].compactMap { name, url in
            guard let url else { return nil }
            return (name, url)
        }

        var openedApp: String?
        for (name, url) in candidates {
            if await UIApplication.shared.open(url) {
                openedApp = name
                break
            }
        }

        if let openedApp {
            lastActivationMessage = "Opened \(openedApp) — waiting for CS_DEBUGGED (PID \(pid))..."
            let enabled = await pollUntilEnabled(timeoutSeconds: 15)
            if !enabled {
                lastActivationMessage = "\(openedApp) opened, but CS_DEBUGGED is still 0. Select MachContainer in \(openedApp) with LocalDevVPN on."
            }
            return enabled
        } else {
            UIPasteboard.general.string = bundleID
            lastActivationMessage = "No StikJIT/StikDebug URL handler responded. Open StikDebug manually and attach to \(bundleID) (copied, PID \(pid))."
            return false
        }
        #else
        lastActivationMessage = "StikJIT activation is only available on iOS."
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
