import Foundation
import Compression
import zlib
import libzstd

public enum BootstrapError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpFailure(Int, String)
    case unsupportedCompression(String)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid upstream URL: \(raw)"
        case .httpFailure(let code, let url):
            return "Upstream server returned HTTP \(code) for \(url)"
        case .unsupportedCompression(let codec):
            return "Archive uses unsupported '\(codec)' compression; supported codecs are .tar, .gz, .xz/.lzma, and .zst."
        case .decompressionFailed(let detail):
            return "Native decompression failed: \(detail)"
        }
    }
}

/// Real upstream Procursus + Sileo / Zebra / Irisin downloader, verifier, and rootless container installer.
public actor ProcursusBootstrapEngine {
    public init() {}

    public func runFullBootstrap(
        containerRoot: URL,
        packageManager: PackageManagerChoice,
        customBootstrapURL: URL? = nil,
        customPackageManagerDebURL: URL? = nil,
        onPhase: @Sendable @escaping (BootstrapPhase) async -> Void,
        onProgress: @Sendable @escaping (Double) async -> Void,
        onLog: @Sendable @escaping (LogLevel, String) async -> Void
    ) async throws {
        await onPhase(.checkingJIT)
        await onProgress(0.05)
        let jbPath = try CoreBridge.prepareRootfs(containerRoot: containerRoot)
        await onLog(.success, "Prepared isolated rootless container at \(jbPath)")

        let stagingDir = containerRoot.appendingPathComponent("var/jb/tmp/bootstrap", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        // 1. Download real upstream Procursus rootless bootstrap
        await onPhase(.downloadingBootstrap)
        let bootstrapURL = customBootstrapURL ?? UpstreamBootstrapCatalog.procursusRootlessURL
        await onLog(.info, "Fetching real Procursus bootstrap: \(bootstrapURL.absoluteString)")
        let bootstrapFile = stagingDir.appendingPathComponent(bootstrapURL.lastPathComponent)
        try await downloadFile(from: bootstrapURL, to: bootstrapFile) { fraction in
            await onProgress(0.05 + fraction * 0.40)
        } onLog: { msg in
            await onLog(.info, msg)
        }

        // 2. Extract bootstrap archive if codec is natively available
        await onPhase(.extractingBootstrap)
        await onProgress(0.50)
        let bootstrapData = try Data(contentsOf: bootstrapFile)
        if bootstrapURL.lastPathComponent.hasSuffix(".tar") {
            let count = try CoreBridge.extractUncompressedTar(bootstrapData, into: containerRoot)
            await onLog(.success, "Extracted \(count) Procursus files into /var/jb")
        } else if bootstrapURL.lastPathComponent.hasSuffix(".tar.gz") || bootstrapURL.lastPathComponent.hasSuffix(".tgz") {
            let tar = try Self.gunzip(bootstrapData)
            let count = try CoreBridge.extractUncompressedTar(tar, into: containerRoot)
            await onLog(.success, "Decompressed gzip and extracted \(count) Procursus files into /var/jb")
        } else if bootstrapURL.lastPathComponent.hasSuffix(".tar.zst") || bootstrapURL.lastPathComponent.hasSuffix(".zst") {
            let tar = try Self.decompressZstd(bootstrapData)
            let count = try CoreBridge.extractUncompressedTar(tar, into: containerRoot)
            await onLog(.success, "Decompressed Zstandard (.tar.zst) via libzstd and extracted \(count) Procursus files into /var/jb")
        } else if bootstrapURL.lastPathComponent.hasSuffix(".tar.xz") || bootstrapURL.lastPathComponent.hasSuffix(".tar.lzma") {
            let tar = try Self.decompressAppleCodec(bootstrapData, algorithm: COMPRESSION_LZMA)
            let count = try CoreBridge.extractUncompressedTar(tar, into: containerRoot)
            await onLog(.success, "Decompressed LZMA/XZ and extracted \(count) Procursus files into /var/jb")
        } else {
            throw BootstrapError.unsupportedCompression(bootstrapFile.pathExtension)
        }

        // 3. Download & install chosen real upstream package manager (.deb)
        await onPhase(.downloadingPackageManager)
        await onProgress(0.65)
        let debURL = customPackageManagerDebURL ?? packageManager.upstreamDebURL
        await onLog(.info, "Fetching real \(packageManager.displayName) \(packageManager.versionLabel): \(debURL.absoluteString)")

        let debFile = stagingDir.appendingPathComponent(debURL.lastPathComponent)
        try await downloadFile(from: debURL, to: debFile) { fraction in
            await onProgress(0.65 + fraction * 0.25)
        } onLog: { msg in
            await onLog(.info, msg)
        }

        await onPhase(.installingPackageManager)
        try await installLocalDeb(
            at: debFile,
            containerRoot: containerRoot,
            onLog: onLog
        )

        // 4. Write real Procursus APT sources configuration
        await onPhase(.configuringApt)
        await onProgress(0.95)
        try writeAPTSources(containerRoot: containerRoot, activePM: packageManager)
        await onLog(.success, "Configured /var/jb/etc/apt/sources.list.d/procursus.sources for \(packageManager.displayName)")

        await onProgress(1.0)
        await onPhase(.ready)
    }

    public func installLocalDeb(
        at debURL: URL,
        containerRoot: URL,
        onLog: @Sendable @escaping (LogLevel, String) async -> Void
    ) async throws {
        let debData = try Data(contentsOf: debURL)
        let layout = try CoreBridge.inspectDeb(data: debData)
        await onLog(
            .info,
            "Verified .deb (\(layout.debianBinary)): control=\(layout.controlMember) (\(layout.controlCompression)), data=\(layout.dataMember) (\(layout.dataCompression))"
        )

        let dataRange = Int(layout.dataOffset)..<Int(layout.dataOffset + layout.dataSize)
        guard dataRange.upperBound <= debData.count else {
            throw BootstrapError.decompressionFailed("data.tar slice exceeds .deb bounds")
        }
        let compressedDataTar = debData.subdata(in: dataRange)
        let rawTar = try decompressMember(compressedDataTar, compression: layout.dataCompression)
        let extracted = try CoreBridge.extractUncompressedTar(rawTar, into: containerRoot)
        await onLog(.success, "Extracted \(extracted) files from \(debURL.lastPathComponent) into isolated container rootfs")

        let ctrlRange = Int(layout.controlOffset)..<Int(layout.controlOffset + layout.controlSize)
        if ctrlRange.upperBound <= debData.count {
            let compressedCtrl = debData.subdata(in: ctrlRange)
            if let rawCtrlTar = try? decompressMember(compressedCtrl, compression: layout.controlCompression),
               let controlText = extractControlFileText(fromTar: rawCtrlTar),
               let pkg = try? CoreBridge.parseDebControl(controlText) {
                try appendDpkgStatus(controlText: controlText, containerRoot: containerRoot)
                await onLog(.success, "Registered \(pkg.package) (\(pkg.version), \(pkg.architecture)) in /var/jb/var/lib/dpkg/status")
            }
        }
    }

    public func loadInstalledPackages(containerRoot: URL) -> [InstalledPackage] {
        let statusFile = containerRoot.appendingPathComponent("var/jb/var/lib/dpkg/status")
        guard let raw = try? String(contentsOf: statusFile, encoding: .utf8) else {
            return []
        }

        let stanzas = raw.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return stanzas.compactMap { stanza in
            try? CoreBridge.parseDebControl(stanza)
        }.sorted { $0.package.localizedCaseInsensitiveCompare($1.package) == .orderedAscending }
    }

    /// Discovers every real `.app` bundle under `/var/jb/Applications` and `/Applications` via Core `mc_vfs_scan_apps`.
    public func scanInstalledApps(containerRoot: URL) -> [InstalledAppRecord] {
        let fm = FileManager.default
        let entries = CoreBridge.scanAppsViaVFS(containerRoot: containerRoot)
        var apps: [InstalledAppRecord] = []

        for entry in entries {
            let bundleURL = URL(fileURLWithPath: entry.hostBundlePath)
            let plist: [String: Any]? = entry.hasInfoPlist
                ? (try? Data(contentsOf: URL(fileURLWithPath: entry.infoPlistPath)))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                : nil

            let fallbackName = bundleURL.deletingPathExtension().lastPathComponent
            let displayName = (plist?["CFBundleDisplayName"] as? String)
                ?? (plist?["CFBundleName"] as? String)
                ?? fallbackName
            let bundleID = (plist?["CFBundleIdentifier"] as? String) ?? "unknown.\(fallbackName.lowercased())"
            let version = (plist?["CFBundleShortVersionString"] as? String)
                ?? (plist?["CFBundleVersion"] as? String)
                ?? "—"
            let exeName = (plist?["CFBundleExecutable"] as? String) ?? fallbackName
            let exePath = entry.executablePath.isEmpty
                ? bundleURL.appendingPathComponent(exeName).path
                : entry.executablePath

            let modDate = (try? fm.attributesOfItem(atPath: bundleURL.path)[.modificationDate] as? Date) ?? .now
            let iconPath = resolveAppIconPath(in: bundleURL, plist: plist)

            apps.append(InstalledAppRecord(
                displayName: displayName,
                bundleIdentifier: bundleID,
                version: version,
                executableName: exeName,
                appBundleHostPath: entry.hostBundlePath,
                executableHostPath: exePath,
                guestExecutablePath: "\(entry.guestBundlePath)/\(exeName)",
                iconHostPath: iconPath,
                hasArm64MachO: entry.hasArm64MachO,
                isArm64eOnly: entry.isArm64eOnly,
                installedAt: modDate
            ))
        }

        return apps.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    public func scanContainerBinaries(containerRoot: URL) -> [ContainerBinary] {
        let fm = FileManager.default
        let searchGuestDirs = [
            "/var/jb/Applications",
            "/var/jb/usr/bin",
            "/var/jb/usr/local/bin",
            "/var/jb/bin"
        ]

        var found: [ContainerBinary] = []
        for guestDir in searchGuestDirs {
            guard let hostDir = try? CoreBridge.translateGuestPath(guestDir, containerRoot: containerRoot) else {
                continue
            }
            let dirURL = URL(fileURLWithPath: hostDir)
            guard let entries = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for entry in entries {
                let values = try? entry.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                let isDir = values?.isDirectory ?? false
                if isDir && entry.pathExtension == "app" {
                    let exeName = entry.deletingPathExtension().lastPathComponent
                    let exeURL = entry.appendingPathComponent(exeName)
                    if fm.fileExists(atPath: exeURL.path) {
                        let exeSize = (try? exeURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        found.append(ContainerBinary(
                            name: entry.lastPathComponent,
                            guestPath: "\(guestDir)/\(entry.lastPathComponent)/\(exeName)",
                            hostPath: exeURL.path,
                            fileSize: UInt64(max(0, exeSize)),
                            isAppBundle: true
                        ))
                    }
                } else if !isDir {
                    found.append(ContainerBinary(
                        name: entry.lastPathComponent,
                        guestPath: "\(guestDir)/\(entry.lastPathComponent)",
                        hostPath: entry.path,
                        fileSize: UInt64(max(0, values?.fileSize ?? 0)),
                        isAppBundle: false
                    ))
                }
            }
        }

        return found.sorted { lhs, rhs in
            if lhs.isAppBundle != rhs.isAppBundle { return lhs.isAppBundle }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func resolveAppIconPath(in appURL: URL, plist: [String: Any]?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let icons = plist?["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: files.reversed())
        }
        if let legacy = plist?["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: legacy.reversed())
        }
        candidates.append(contentsOf: ["AppIcon60x60@3x", "AppIcon60x60@2x", "AppIcon76x76@2x", "Icon@2x", "Icon"])

        for base in candidates {
            for suffix in ["", "@3x.png", "@2x.png", ".png"] {
                let candidateURL = appURL.appendingPathComponent(base + suffix)
                if fm.fileExists(atPath: candidateURL.path) {
                    return candidateURL.path
                }
            }
        }
        return nil
    }

    private func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @Sendable @escaping (Double) async -> Void,
        onLog: @Sendable @escaping (String) async -> Void
    ) async throws {
        var req = URLRequest(url: url, timeoutInterval: 60)
        req.setValue("MachContainer/1.0 (iOS)", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BootstrapError.httpFailure(http.statusCode, url.absoluteString)
        }

        let expected = response.expectedContentLength
        var buffer = Data()
        if expected > 0 {
            buffer.reserveCapacity(Int(min(expected, 64 * 1024 * 1024)))
        }

        var lastReportCount = 0
        for try await byte in asyncBytes {
            buffer.append(byte)
            if buffer.count - lastReportCount >= 131_072 {
                lastReportCount = buffer.count
                if expected > 0 {
                    await onProgress(min(1.0, Double(buffer.count) / Double(expected)))
                }
            }
        }

        try buffer.write(to: destination, options: .atomic)
        await onProgress(1.0)
        let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(buffer.count), countStyle: .file)
        await onLog("Saved \(destination.lastPathComponent) (\(sizeStr))")
    }

    private func decompressMember(_ data: Data, compression: String) throws -> Data {
        switch compression {
        case "none":
            return data
        case "gzip":
            return try Self.gunzip(data)
        case "zstd", "zst":
            return try Self.decompressZstd(data)
        case "xz", "lzma":
            return try Self.decompressAppleCodec(data, algorithm: COMPRESSION_LZMA)
        default:
            throw BootstrapError.unsupportedCompression(compression)
        }
    }

    private func writeAPTSources(containerRoot: URL, activePM: PackageManagerChoice) throws {
        let dir = containerRoot.appendingPathComponent("var/jb/etc/apt/sources.list.d", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("procursus.sources")
        let content = """
        Types: deb
        URIs: https://apt.procurs.us/
        Suites: iphoneos-arm64/1900
        Components: main

        Types: deb
        URIs: \(activePM.upstreamRepoBaseURL.absoluteString)/
        Suites: ./
        Components:
        """
        try content.write(to: file, atomically: true, encoding: .utf8)
    }

    private func appendDpkgStatus(controlText: String, containerRoot: URL) throws {
        let dpkgDir = containerRoot.appendingPathComponent("var/jb/var/lib/dpkg", isDirectory: true)
        try FileManager.default.createDirectory(at: dpkgDir, withIntermediateDirectories: true)
        let statusFile = dpkgDir.appendingPathComponent("status")
        let normalized = controlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = "\(normalized)\nStatus: install ok installed\n\n"
        if FileManager.default.fileExists(atPath: statusFile.path) {
            let existing = (try? String(contentsOf: statusFile, encoding: .utf8)) ?? ""
            try (existing + entry).write(to: statusFile, atomically: true, encoding: .utf8)
        } else {
            try entry.write(to: statusFile, atomically: true, encoding: .utf8)
        }
    }

    private func extractControlFileText(fromTar tarData: Data) -> String? {
        var offset = 0
        while offset + 512 <= tarData.count {
            let header = tarData[offset..<(offset + 512)]
            if header.allSatisfy({ $0 == 0 }) { break }

            let nameBytes = header.prefix(100).prefix { $0 != 0 }
            let name = String(decoding: nameBytes, as: UTF8.self)
            let sizeBytes = header[header.startIndex + 124 ..< header.startIndex + 136]
                .prefix { $0 != 0 && $0 != 32 }
            let sizeOctal = String(decoding: sizeBytes, as: UTF8.self)
            let fileSize = Int(sizeOctal, radix: 8) ?? 0

            let bodyStart = offset + 512
            let bodyEnd = bodyStart + fileSize
            if (name == "control" || name == "./control") && bodyEnd <= tarData.count {
                return String(decoding: tarData[bodyStart..<bodyEnd], as: UTF8.self)
            }

            let padded = ((fileSize + 511) / 512) * 512
            offset = bodyStart + padded
        }
        return nil
    }


    /// Streaming Zstandard decompression via official `facebook/zstd` (`libzstd`) SwiftPM package.
    private static func decompressZstd(_ data: Data) throws -> Data {
        guard let dstream = ZSTD_createDStream() else {
            throw BootstrapError.decompressionFailed("Failed to allocate ZSTD_DStream.")
        }
        defer { ZSTD_freeDStream(dstream) }

        let initStatus = ZSTD_initDStream(dstream)
        if ZSTD_isError(initStatus) != 0 {
            let reason = String(cString: ZSTD_getErrorName(initStatus))
            throw BootstrapError.decompressionFailed("ZSTD_initDStream failed: \(reason)")
        }

        let chunkSize = max(Int(ZSTD_DStreamOutSize()), 65_536)
        let maxDecompressedBytes = 512 * 1024 * 1024
        var outChunk = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()

        try data.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.baseAddress else { return }
            var inBuf = ZSTD_inBuffer(src: inBase, size: rawIn.count, pos: 0)

            var lastStatus: Int = 1
            while inBuf.pos < inBuf.size || lastStatus > 0 {
                let prevInPos = inBuf.pos
                let prevOutCount = output.count
                let status: Int = outChunk.withUnsafeMutableBytes { rawOut in
                    var outBuf = ZSTD_outBuffer(dst: rawOut.baseAddress, size: rawOut.count, pos: 0)
                    let ret = ZSTD_decompressStream(dstream, &outBuf, &inBuf)
                    if ZSTD_isError(ret) == 0 && outBuf.pos > 0, let dst = rawOut.baseAddress {
                        output.append(dst.assumingMemoryBound(to: UInt8.self), count: outBuf.pos)
                    }
                    return ret
                }
                if ZSTD_isError(status) != 0 {
                    let reason = String(cString: ZSTD_getErrorName(status))
                    throw BootstrapError.decompressionFailed("Zstandard decode failed: \(reason)")
                }
                lastStatus = status
                if output.count > maxDecompressedBytes {
                    throw BootstrapError.decompressionFailed("Zstandard payload exceeded 512 MB safety cap.")
                }
                if inBuf.pos == prevInPos && output.count == prevOutCount {
                    break
                }
            }
        }

        guard !output.isEmpty else {
            throw BootstrapError.decompressionFailed("Zstandard stream produced 0 bytes.")
        }
        return output
    }

    private static func gunzip(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw BootstrapError.decompressionFailed("inflateInit2 failed (\(initStatus))")
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 65_536
        var outChunk = [UInt8](repeating: 0, count: chunkSize)

        let result: Int32 = input.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return Z_DATA_ERROR }
            stream.next_in = UnsafeMutablePointer(mutating: inBase)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            while status == Z_OK {
                outChunk.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(outChunk, count: produced)
                }
            }
            return status
        }

        guard result == Z_STREAM_END else {
            throw BootstrapError.decompressionFailed("gzip inflate ended with status \(result)")
        }
        return output
    }

    private static func decompressAppleCodec(_ input: Data, algorithm: compression_algorithm) throws -> Data {
        var output = Data()
        let bufferSize = 65_536
        var dstBuffer = [UInt8](repeating: 0, count: bufferSize)

        let dummyStream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { dummyStream.deallocate() }

        guard compression_stream_init(dummyStream, COMPRESSION_STREAM_DECODE, algorithm) == COMPRESSION_STATUS_OK else {
            throw BootstrapError.decompressionFailed("Could not initialize Apple Compression stream")
        }
        defer { compression_stream_destroy(dummyStream) }

        try input.withUnsafeBytes { rawIn in
            guard let inPtr = rawIn.bindMemory(to: UInt8.self).baseAddress else {
                throw BootstrapError.decompressionFailed("Empty input buffer")
            }
            dummyStream.pointee.src_ptr = inPtr
            dummyStream.pointee.src_size = input.count

            while true {
                let status: compression_status = dstBuffer.withUnsafeMutableBufferPointer { dst in
                    dummyStream.pointee.dst_ptr = dst.baseAddress!
                    dummyStream.pointee.dst_size = bufferSize
                    return compression_stream_process(dummyStream, 0)
                }
                let produced = bufferSize - dummyStream.pointee.dst_size
                if produced > 0 {
                    output.append(dstBuffer, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_ERROR {
                    throw BootstrapError.decompressionFailed("Apple Compression stream returned error")
                }
            }
        }
        return output
    }
}
