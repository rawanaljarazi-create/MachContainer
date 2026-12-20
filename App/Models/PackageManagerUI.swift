import Foundation

public extension PackageManagerChoice {
    var subtitle: String {
        switch self {
        case .sileo:
            return "Modern Swift APT frontend built for Procursus rootless (iphoneos-arm64)."
        case .zebra:
            return "Fast Objective-C APT package manager with broad repo compatibility."
        case .irisin:
            return "Lightweight native rootless package manager for modern iOS."
        }
    }

    var systemImage: String {
        switch self {
        case .sileo: return "shippingbox.fill"
        case .zebra: return "tray.full.fill"
        case .irisin: return "sparkles.rectangle.stack.fill"
        }
    }

    var upstreamRepoBaseURL: URL {
        switch self {
        case .sileo:
            return URL(string: "https://repos.getsileo.app")!
        case .zebra:
            return URL(string: "https://getzbra.com/repo")!
        case .irisin:
            return URL(string: "https://apt.procurs.us")!
        }
    }
}

public extension BootstrapPhase {
    var displayTitle: String {
        switch self {
        case .idle: return "Ready"
        case .checkingJIT: return "Checking StikJIT & Rootfs"
        case .downloadingBootstrap: return "Downloading Procursus Bootstrap"
        case .extractingBootstrap: return "Extracting Procursus Rootfs"
        case .downloadingPackageManager: return "Downloading Package Manager .deb"
        case .installingPackageManager: return "Installing Package Manager .deb"
        case .configuringApt: return "Configuring APT & dpkg Status"
        case .ready: return "Bootstrap Complete"
        case .failed: return "Bootstrap Failed"
        }
    }
}

public extension MemoryRegionSnapshot {
    var protString: String {
        let r = (protectionMask & 1) != 0 ? "R" : "-"
        let w = (protectionMask & 2) != 0 ? "W" : "-"
        let x = (protectionMask & 4) != 0 ? "X" : "-"
        return "\(r)\(w)\(x)"
    }
}
