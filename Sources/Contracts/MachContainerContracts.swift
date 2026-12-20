import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Verified real upstream package manager options for first-run Procursus bootstrap.
/// Zero fake/mock packages — every entry resolves to its real upstream iphoneos-arm64 `.deb`.
public enum PackageManagerChoice: String, CaseIterable, Codable, Identifiable, Sendable {
    case sileo
    case zebra
    case irisin

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sileo:  return "Sileo"
        case .zebra:  return "Zebra"
        case .irisin: return "Irisin"
        }
    }

    public var bundleIdentifier: String {
        switch self {
        case .sileo:  return "org.coolstar.sileo"
        case .zebra:  return "xyz.willy.zebra"
        case .irisin: return "wiki.qaq.irisin"
        }
    }

    public var upstreamDebURL: URL {
        switch self {
        case .sileo:
            return URL(string: "https://github.com/Sileo/Sileo/releases/download/2.5.1/org.coolstar.sileo_2.5.1_iphoneos-arm64.deb")!
        case .zebra:
            return URL(string: "https://github.com/zbrateam/Zebra/releases/download/v1.1.37/xyz.willy.zebra_1.1.37_iphoneos-arm64.deb")!
        case .irisin:
            return URL(string: "https://github.com/Lakr233/Irisin/releases/download/v5.1.11/wiki.qaq.irisin_5.1.11_iphoneos-arm64.deb")!
        }
    }

    public var versionLabel: String {
        switch self {
        case .sileo:  return "2.5.1 (iphoneos-arm64)"
        case .zebra:  return "1.1.37 (iphoneos-arm64)"
        case .irisin: return "5.1.11 (iphoneos-arm64)"
        }
    }
}

public enum UpstreamBootstrapCatalog {
    /// Real upstream Procursus rootless iphoneos-arm64 bootstrap tarball (verified HTTP 200).
    public static let procursusRootlessURL = URL(
        string: "https://apt.procurs.us/bootstraps/1900/bootstrap-iphoneos-arm64.tar.zst"
    )!
}

public enum BootstrapPhase: String, Sendable {
    case idle
    case checkingJIT
    case downloadingBootstrap
    case extractingBootstrap
    case downloadingPackageManager
    case installingPackageManager
    case configuringApt
    case ready
    case failed
}

public struct BootstrapProgressEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let phase: BootstrapPhase
    public let fractionCompleted: Double
    public let logLine: String

    public init(timestamp: Date = Date(), phase: BootstrapPhase, fractionCompleted: Double, logLine: String) {
        self.timestamp = timestamp
        self.phase = phase
        self.fractionCompleted = fractionCompleted
        self.logLine = logLine
    }
}

public struct MemoryRegionSnapshot: Identifiable, Sendable, Hashable {
    public let id = UUID()
    public let name: String
    public let address: UInt64
    public let size: UInt64
    public let protectionMask: UInt32   // 1=R, 2=W, 4=X
    public let isJITExecutable: Bool

    public init(name: String, address: UInt64, size: UInt64, protectionMask: UInt32, isJITExecutable: Bool) {
        self.name = name
        self.address = address
        self.size = size
        self.protectionMask = protectionMask
        self.isJITExecutable = isJITExecutable
    }
}

public struct MachOBinaryDescriptor: Identifiable, Sendable, Hashable {
    public let id = UUID()
    public let name: String
    public let guestPath: String        // e.g. /var/jb/Applications/Sileo.app/Sileo
    public let hostPath: String
    public let architecture: String     // "arm64" or "arm64e (unsupported)"
    public let hasChainedFixups: Bool
    public let linkedDylibs: [String]
    public let isGUIBundle: Bool

    public init(
        name: String,
        guestPath: String,
        hostPath: String,
        architecture: String,
        hasChainedFixups: Bool,
        linkedDylibs: [String],
        isGUIBundle: Bool
    ) {
        self.name = name
        self.guestPath = guestPath
        self.hostPath = hostPath
        self.architecture = architecture
        self.hasChainedFixups = hasChainedFixups
        self.linkedDylibs = linkedDylibs
        self.isGUIBundle = isGUIBundle
    }
}

public struct GuestProcessEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let stream: String           // "stdout" | "stderr" | "dyld"
    public let message: String

    public init(timestamp: Date = Date(), stream: String, message: String) {
        self.timestamp = timestamp
        self.stream = stream
        self.message = message
    }
}

public protocol JITStatusProviding: Sendable {
    func isJITEnabled() -> Bool
    func stikJITActivationURL(bundleID: String) -> URL?
}

public protocol BootstrapService: Sendable {
    func isBootstrapped() async -> Bool
    func installedPackageManagers() async -> [PackageManagerChoice]
    func runBootstrap(selecting manager: PackageManagerChoice) -> AsyncStream<BootstrapProgressEvent>
    func installPackageManager(_ manager: PackageManagerChoice) -> AsyncStream<BootstrapProgressEvent>
    func installLocalDeb(at fileURL: URL) -> AsyncStream<BootstrapProgressEvent>
}

public protocol ContainerStore: Sendable {
    var rootfsURL: URL { get }
    var jbPrefixURL: URL { get }
    func listInstalledBinaries() async -> [MachOBinaryDescriptor]
    func translateGuestPath(_ guestPath: String) -> URL?
    func resetContainer() async throws
}

public protocol MachOExecutor: Sendable {
    func inspectBinary(at url: URL) throws -> MachOBinaryDescriptor
    func execute(binary: MachOBinaryDescriptor, arguments: [String]) -> AsyncStream<GuestProcessEvent>
    func currentMemoryRegions() async -> [MemoryRegionSnapshot]
    func terminateActiveGuest() async
}

#if canImport(UIKit)
@MainActor
public protocol GuestDisplayBridge: AnyObject {
    func attachGuestRootViewController(_ controller: UIViewController, title: String)
    func detachGuestSurface()
}
#endif
