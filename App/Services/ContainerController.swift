import Foundation
#if canImport(UIKit)
import UIKit
#endif
import Observation
import Darwin

@MainActor
@Observable
public final class ContainerController {
    private enum DefaultsKey {
        static let bootstrapped = "machcontainer.bootstrapped.v1"
        static let activePackageManager = "machcontainer.activePM.v1"
    }

    public let jitManager: JITStatusManager
    #if canImport(UIKit)
    public let guestSurfaceHost = GuestDisplaySurfaceHost()
    #endif
    public let containerRoot: URL
    private let bootstrapEngine = ProcursusBootstrapEngine()

    public var isBootstrapped: Bool
    public var selectedPackageManager: PackageManagerChoice
    public var customBootstrapURLText: String = ""
    public var customDebURLText: String = ""

    public private(set) var bootstrapPhase: BootstrapPhase = .idle
    public private(set) var bootstrapProgress: Double = 0.0
    public private(set) var isBusy: Bool = false
    public private(set) var logs: [LogEntry] = []

    public private(set) var installedApps: [InstalledAppRecord] = []
    public private(set) var installedPackages: [InstalledPackage] = []
    public private(set) var containerBinaries: [ContainerBinary] = []
    public private(set) var inspectedMachO: MachOInspectionSummary?
    public private(set) var lastExecutionReport: GuestExecutionReport?
    public private(set) var lastErrorMessage: String?

    private var appsDirWatchers: [DispatchSourceFileSystemObject] = []

    public init(jitManager: JITStatusManager = JITStatusManager()) {
        self.jitManager = jitManager

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.containerRoot = docs.appendingPathComponent("rootfs", isDirectory: true)

        let defaults = UserDefaults.standard
        self.isBootstrapped = defaults.bool(forKey: DefaultsKey.bootstrapped)
        if let savedRaw = defaults.string(forKey: DefaultsKey.activePackageManager),
           let savedPM = PackageManagerChoice(rawValue: savedRaw) {
            self.selectedPackageManager = savedPM
        } else {
            self.selectedPackageManager = .sileo
        }
    }

    public var jbRootPath: String {
        containerRoot.appendingPathComponent("var/jb").path
    }

    public func appendLog(_ level: LogLevel, _ message: String) {
        logs.append(LogEntry(level: level, message: message))
        if logs.count > 500 {
            logs.removeFirst(logs.count - 500)
        }
    }

    public func clearLogs() {
        logs.removeAll()
    }

    /// Watches both `/var/jb/Applications` and `/Applications` so any `.app` installed via Sileo, Zebra, Irisin, dpkg, or Files expands the Apps list automatically.
    public func startWatchingInstalledApps() {
        stopWatchingInstalledApps()
        let paths = [
            containerRoot.appendingPathComponent("var/jb/Applications", isDirectory: true),
            containerRoot.appendingPathComponent("Applications", isDirectory: true)
        ]

        for appsURL in paths {
            try? FileManager.default.createDirectory(at: appsURL, withIntermediateDirectories: true)
            let fd = open(appsURL.path, O_EVTONLY)
            guard fd >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.refreshContainerInventory()
                }
            }
            source.setCancelHandler {
                close(fd)
            }
            appsDirWatchers.append(source)
            source.resume()
        }
    }

    public func stopWatchingInstalledApps() {
        for watcher in appsDirWatchers {
            watcher.cancel()
        }
        appsDirWatchers.removeAll()
    }

    public func refreshContainerInventory() async {
        jitManager.refresh()
        let root = containerRoot
        let apps = await bootstrapEngine.scanInstalledApps(containerRoot: root)
        let pkgs = await bootstrapEngine.loadInstalledPackages(containerRoot: root)
        let bins = await bootstrapEngine.scanContainerBinaries(containerRoot: root)
        installedApps = apps
        installedPackages = pkgs
        containerBinaries = bins
    }

    public func startBootstrap() {
        guard !isBusy else { return }
        lastErrorMessage = nil
        isBusy = true
        bootstrapProgress = 0
        bootstrapPhase = .checkingJIT
        appendLog(.info, "Starting Procursus rootless bootstrap with \(selectedPackageManager.displayName)...")

        let customBoot = URL(string: customBootstrapURLText.trimmingCharacters(in: .whitespacesAndNewlines))
        let customDeb = URL(string: customDebURLText.trimmingCharacters(in: .whitespacesAndNewlines))
        let chosenPM = selectedPackageManager
        let root = containerRoot

        Task {
            do {
                try await bootstrapEngine.runFullBootstrap(
                    containerRoot: root,
                    packageManager: chosenPM,
                    customBootstrapURL: customBoot,
                    customPackageManagerDebURL: customDeb,
                    onPhase: { [weak self] phase in
                        await MainActor.run { self?.bootstrapPhase = phase }
                    },
                    onProgress: { [weak self] value in
                        await MainActor.run { self?.bootstrapProgress = value }
                    },
                    onLog: { [weak self] level, msg in
                        await MainActor.run { self?.appendLog(level, msg) }
                    }
                )
                isBootstrapped = true
                UserDefaults.standard.set(true, forKey: DefaultsKey.bootstrapped)
                UserDefaults.standard.set(chosenPM.rawValue, forKey: DefaultsKey.activePackageManager)
                startWatchingInstalledApps()
                await refreshContainerInventory()
            } catch {
                bootstrapPhase = .failed
                lastErrorMessage = error.localizedDescription
                appendLog(.error, error.localizedDescription)
            }
            isBusy = false
        }
    }

    public func installAdditionalPackageManager(_ pm: PackageManagerChoice) {
        guard !isBusy else { return }
        lastErrorMessage = nil
        isBusy = true
        selectedPackageManager = pm
        UserDefaults.standard.set(pm.rawValue, forKey: DefaultsKey.activePackageManager)
        appendLog(.info, "Downloading real upstream \(pm.displayName) \(pm.versionLabel)...")

        let root = containerRoot
        let debURL = pm.upstreamDebURL
        Task {
            do {
                let tmp = root.appendingPathComponent("var/jb/tmp/\(debURL.lastPathComponent)")
                try FileManager.default.createDirectory(at: tmp.deletingLastPathComponent(), withIntermediateDirectories: true)
                let (data, _) = try await URLSession.shared.data(from: debURL)
                try data.write(to: tmp, options: .atomic)
                try await bootstrapEngine.installLocalDeb(at: tmp, containerRoot: root) { [weak self] level, msg in
                    await MainActor.run { self?.appendLog(level, msg) }
                }
                await refreshContainerInventory()
            } catch {
                lastErrorMessage = error.localizedDescription
                appendLog(.error, error.localizedDescription)
            }
            isBusy = false
        }
    }

    public func importFile(from pickedURL: URL) {
        guard !isBusy else { return }
        lastErrorMessage = nil
        isBusy = true

        let accessed = pickedURL.startAccessingSecurityScopedResource()
        let root = containerRoot
        let engine = bootstrapEngine
        let fileName = pickedURL.lastPathComponent
        let ext = pickedURL.pathExtension.lowercased()

        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                if accessed { pickedURL.stopAccessingSecurityScopedResource() }
            }
            do {
                _ = try CoreBridge.prepareRootfs(containerRoot: root)
                if ext == "deb" {
                    let staging = root.appendingPathComponent("var/jb/tmp/\(fileName)")
                    try FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let data = try Data(contentsOf: pickedURL)
                    try data.write(to: staging, options: .atomic)
                    try await engine.installLocalDeb(at: staging, containerRoot: root) { level, msg in
                        await MainActor.run { self?.appendLog(level, msg) }
                    }
                    await MainActor.run { self?.isBusy = false }
                    await self?.refreshContainerInventory()
                } else {
                    let binDest = root.appendingPathComponent("var/jb/usr/local/bin/\(fileName)")
                    try FileManager.default.createDirectory(at: binDest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let data = try Data(contentsOf: pickedURL)
                    try data.write(to: binDest, options: .atomic)
                    let summary = try CoreBridge.inspectMachO(at: binDest.path)
                    await MainActor.run {
                        self?.inspectedMachO = summary
                        self?.appendLog(.success, "Imported Mach-O binary '\(fileName)' (\(summary.segments.count) segments, \(summary.dylibs.count) dylibs)")
                        self?.isBusy = false
                    }
                    await self?.refreshContainerInventory()
                }
            } catch {
                await MainActor.run {
                    self?.lastErrorMessage = error.localizedDescription
                    self?.appendLog(.error, error.localizedDescription)
                    self?.isBusy = false
                }
            }
        }
    }

    public func inspectBinary(at path: String) {
        lastErrorMessage = nil
        do {
            let summary = try CoreBridge.inspectMachO(at: path)
            inspectedMachO = summary
            appendLog(.info, "Parsed Mach-O \(URL(fileURLWithPath: path).lastPathComponent): \(summary.segments.count) segments, \(summary.dylibs.count) dylibs, arm64e=\(summary.isArm64e)")
        } catch {
            lastErrorMessage = error.localizedDescription
            appendLog(.error, error.localizedDescription)
        }
    }


    /// Launches a guest UIKit `.app` bundle on the main actor via `GuestDisplaySurfaceHost`
    /// instead of jumping into `UIApplicationMain` on a background thread (which crashes the host UIApplication).
    public func launchGuestApp(_ app: InstalledAppRecord) {
        guard !isBusy else { return }
        lastErrorMessage = nil

        do {
            try jitManager.requireJIT()
        } catch {
            lastErrorMessage = error.localizedDescription
            appendLog(.warning, error.localizedDescription)
            return
        }

        // Verify the Mach-O header first without invoking UIApplicationMain on a background thread.
        do {
            let summary = try CoreBridge.inspectMachO(at: app.executableHostPath)
            inspectedMachO = summary
            if summary.isArm64e {
                let msg = "\(app.displayName) is arm64e-only (PAC) and cannot run under sideloaded arm64."
                lastErrorMessage = msg
                appendLog(.error, msg)
                return
            }
            let linksUIKit = summary.dylibs.contains { $0.contains("UIKit") }
            if !linksUIKit {
                runGuestBinary(at: app.executableHostPath, arguments: [])
                return
            }
            let patchDir = FileManager.default.temporaryDirectory.appendingPathComponent("mc_guest_dylibs", isDirectory: true)
            try FileManager.default.createDirectory(at: patchDir, withIntermediateDirectories: true)
            let patchedURL = patchDir.appendingPathComponent("\(app.executableName).dylib")
            let patchStatus = mc_macho_patch_to_dylib(app.executableHostPath, patchedURL.path)
            guard patchStatus == MC_OK else {
                let msg = "Failed to patch \(app.displayName) to MH_DYLIB: \(CoreBridge.statusMessage(patchStatus))"
                lastErrorMessage = msg
                appendLog(.error, msg)
                return
            }

            guard dlopen(patchedURL.path, RTLD_NOW | RTLD_GLOBAL) != nil else {
                let dlErr = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
                let msg = "AMFI/dyld blocked unsigned MH_DYLIB dlopen for \(app.displayName) (needs team-cert re-signing like LiveContainer): \(dlErr)"
                lastErrorMessage = msg
                appendLog(.warning, msg)
                return
            }

            #if canImport(UIKit)
            if let guestBundle = Bundle(path: app.appBundleHostPath),
               let sbName = guestBundle.object(forInfoDictionaryKey: "UIMainStoryboardFile") as? String,
               !sbName.isEmpty,
               let rootVC = UIStoryboard(name: sbName, bundle: guestBundle).instantiateInitialViewController() {
                guestSurfaceHost.attachGuestRootViewController(rootVC, title: app.displayName)
                appendLog(.success, "Launched \(app.displayName) UIKit storyboard inside GuestDisplaySurfaceHost.")
                return
            }
            #endif
            let msg = "Loaded \(app.displayName) via dlopen, but no UIMainStoryboardFile root controller was found in Info.plist."
            lastErrorMessage = msg
            appendLog(.info, msg)
        } catch {
            lastErrorMessage = error.localizedDescription
            appendLog(.error, error.localizedDescription)
        }
    }

    public func runGuestBinary(at path: String, arguments: [String]) {
        guard !isBusy else { return }
        lastErrorMessage = nil

        do {
            try jitManager.requireJIT()
        } catch {
            lastErrorMessage = error.localizedDescription
            appendLog(.warning, error.localizedDescription)
            return
        }

        isBusy = true
        appendLog(.info, "Loading & executing \(URL(fileURLWithPath: path).lastPathComponent) under StikJIT...")

        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let report = try CoreBridge.executeGuestMachO(at: path, arguments: arguments, requireExecProt: true)
                await MainActor.run {
                    self?.lastExecutionReport = report
                    self?.appendLog(.success, report.output)
                    self?.isBusy = false
                }
            } catch {
                await MainActor.run {
                    self?.lastErrorMessage = error.localizedDescription
                    self?.appendLog(.error, error.localizedDescription)
                    self?.isBusy = false
                }
            }
        }
    }

    public func resetContainer() {
        guard !isBusy else { return }
        stopWatchingInstalledApps()
        try? FileManager.default.removeItem(at: containerRoot)
        isBootstrapped = false
        installedApps.removeAll()
        installedPackages.removeAll()
        containerBinaries.removeAll()
        inspectedMachO = nil
        lastExecutionReport = nil
        bootstrapPhase = .idle
        bootstrapProgress = 0
        UserDefaults.standard.set(false, forKey: DefaultsKey.bootstrapped)
        appendLog(.warning, "Container rootfs reset.")
    }
}
