import Foundation

public enum LogLevel: String, Sendable {
    case info = "INFO"
    case success = "OK"
    case warning = "WARN"
    case error = "ERR"
    case stdout = "OUT"
    case stderr = "STDERR"
}

public struct LogEntry: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let message: String

    public init(id: UUID = UUID(), timestamp: Date = .now, level: LogLevel, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

public struct InstalledPackage: Identifiable, Sendable, Hashable {
    public var id: String { "\(package)-\(version)" }
    public let package: String
    public let version: String
    public let architecture: String
    public let maintainer: String
    public let description: String
    public let status: String
}

/// Real `.app` bundle discovered inside `<AppContainer>/Documents/rootfs/var/jb/Applications/`.
public struct InstalledAppRecord: Identifiable, Sendable, Hashable {
    public var id: String { appBundleHostPath }
    public let displayName: String
    public let bundleIdentifier: String
    public let version: String
    public let executableName: String
    public let appBundleHostPath: String
    public let executableHostPath: String
    public let guestExecutablePath: String
    public let iconHostPath: String?
    public let hasArm64MachO: Bool
    public let isArm64eOnly: Bool
    public let installedAt: Date
}

public struct ContainerBinary: Identifiable, Sendable, Hashable {
    public var id: String { hostPath }
    public let name: String
    public let guestPath: String
    public let hostPath: String
    public let fileSize: UInt64
    public let isAppBundle: Bool
}

public struct MachOSegmentSummary: Identifiable, Sendable, Hashable {
    public var id: String { "\(name)-\(vmaddr)" }
    public let name: String
    public let vmaddr: UInt64
    public let vmsize: UInt64
    public let fileoff: UInt64
    public let filesize: UInt64
    public let initprot: UInt32
    public let maxprot: UInt32
    public let sectionCount: UInt32

    public var protString: String {
        let r = (initprot & 1) != 0 ? "R" : "-"
        let w = (initprot & 2) != 0 ? "W" : "-"
        let x = (initprot & 4) != 0 ? "X" : "-"
        return "\(r)\(w)\(x)"
    }
}

public struct MachOInspectionSummary: Sendable, Hashable {
    public let path: String
    public let isFat: Bool
    public let isArm64e: Bool
    public let isEncrypted: Bool
    public let hasChainedFixups: Bool
    public let hasDyldInfo: Bool
    public let hasCodeSignature: Bool
    public let entryOffset: UInt64
    public let sliceOffset: UInt64
    public let sliceSize: UInt64
    public let segments: [MachOSegmentSummary]
    public let dylibs: [String]
    public let rpaths: [String]
}

public struct GuestExecutionReport: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let binaryPath: String
    public let arguments: [String]
    public let startedAt: Date
    public let durationMs: Double
    public let exitCode: Int32
    public let exitedViaTrap: Bool
    public let fixupsApplied: UInt32
    public let symbolsBound: UInt32
    public let jitRXActive: Bool
    public let regions: [MemoryRegionSnapshot]
    public let output: String

    public init(
        id: UUID = UUID(),
        binaryPath: String,
        arguments: [String],
        startedAt: Date = .now,
        durationMs: Double,
        exitCode: Int32,
        exitedViaTrap: Bool,
        fixupsApplied: UInt32,
        symbolsBound: UInt32,
        jitRXActive: Bool,
        regions: [MemoryRegionSnapshot],
        output: String
    ) {
        self.id = id
        self.binaryPath = binaryPath
        self.arguments = arguments
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.exitCode = exitCode
        self.exitedViaTrap = exitedViaTrap
        self.fixupsApplied = fixupsApplied
        self.symbolsBound = symbolsBound
        self.jitRXActive = jitRXActive
        self.regions = regions
        self.output = output
    }
}

public struct DebInspectionSummary: Sendable, Hashable {
    public let debianBinary: String
    public let controlMember: String
    public let controlOffset: UInt64
    public let controlSize: UInt64
    public let controlCompression: String
    public let dataMember: String
    public let dataOffset: UInt64
    public let dataSize: UInt64
    public let dataCompression: String
}
