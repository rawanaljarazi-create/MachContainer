import Foundation

public enum CoreBridgeError: LocalizedError, Sendable {
    case coreStatus(Int32, String)
    case readFailed(String)
    case invalidPath(String)

    public var errorDescription: String? {
        switch self {
        case .coreStatus(let code, let desc):
            return "Core error (\(code)): \(desc)"
        case .readFailed(let path):
            return "Could not read file at \(path)."
        case .invalidPath(let path):
            return "Invalid or escaped container path: \(path)"
        }
    }
}

/// Safe Swift wrapper around the C11 MachContainer Core (`mc_vfs_*`, `mc_macho_*`, `mc_deb_*`, `mc_runtime_*`).
public enum CoreBridge {
    public static func statusMessage(_ status: mc_status_t) -> String {
        guard let ptr = mc_status_string(status) else {
            return "Unknown status (\(status.rawValue))"
        }
        let base = String(cString: ptr)
        if let detailPtr = mc_macho_last_error_detail(), detailPtr[0] != 0 {
            return "\(base): \(String(cString: detailPtr))"
        }
        return base
    }

    public static func prepareRootfs(containerRoot: URL) throws -> String {
        var vfs = mc_vfs_t()
        let initStatus = mc_vfs_init(&vfs, containerRoot.path)
        guard initStatus == MC_OK else {
            throw CoreBridgeError.coreStatus(initStatus.rawValue, statusMessage(initStatus))
        }
        let prepStatus = mc_vfs_prepare_layout(&vfs)
        guard prepStatus == MC_OK else {
            throw CoreBridgeError.coreStatus(prepStatus.rawValue, statusMessage(prepStatus))
        }
        return decodeCString(vfs.jb_prefix)
    }

    public static func translateGuestPath(_ guestPath: String, containerRoot: URL) throws -> String {
        var vfs = mc_vfs_t()
        let initStatus = mc_vfs_init(&vfs, containerRoot.path)
        guard initStatus == MC_OK else {
            throw CoreBridgeError.coreStatus(initStatus.rawValue, statusMessage(initStatus))
        }
        var outBuf = [CChar](repeating: 0, count: Int(MC_MAX_PATH))
        let st = mc_vfs_translate(&vfs, guestPath, &outBuf, outBuf.count)
        guard st == MC_OK else {
            throw CoreBridgeError.invalidPath(guestPath)
        }
        return String(cString: outBuf)
    }


    public struct VFSAppEntry: Sendable, Hashable {
        public let bundleName: String
        public let guestBundlePath: String
        public let hostBundlePath: String
        public let infoPlistPath: String
        public let executablePath: String
        public let hasInfoPlist: Bool
        public let hasArm64MachO: Bool
        public let isArm64eOnly: Bool
    }

    public static func scanAppsViaVFS(containerRoot: URL) -> [VFSAppEntry] {
        var vfs = mc_vfs_t()
        guard mc_vfs_init(&vfs, containerRoot.path) == MC_OK else { return [] }
        var rawApps = [mc_app_entry_t](repeating: mc_app_entry_t(), count: Int(MC_MAX_APPS))
        let count = rawApps.withUnsafeMutableBufferPointer { buf -> UInt32 in
            guard let base = buf.baseAddress else { return 0 }
            return mc_vfs_scan_apps(&vfs, base, UInt32(buf.count))
        }
        return rawApps.prefix(Int(count)).map { item in
            VFSAppEntry(
                bundleName: decodeCString(item.bundle_name),
                guestBundlePath: decodeCString(item.guest_bundle_path),
                hostBundlePath: decodeCString(item.host_bundle_path),
                infoPlistPath: decodeCString(item.info_plist_path),
                executablePath: decodeCString(item.executable_path),
                hasInfoPlist: item.has_info_plist,
                hasArm64MachO: item.has_arm64_macho,
                isArm64eOnly: item.is_arm64e_only
            )
        }
    }

    public static func inspectMachO(at path: String) throws -> MachOInspectionSummary {
        var info = mc_macho_info_t()
        let status = mc_macho_parse_file(path, &info)
        guard status == MC_OK else {
            throw CoreBridgeError.coreStatus(status.rawValue, statusMessage(status))
        }

        let segments: [MachOSegmentSummary] = withUnsafeBytes(of: info.segments) { raw in
            let typed = raw.bindMemory(to: mc_segment_t.self)
            let count = min(Int(info.segment_count), typed.count)
            return (0..<count).map { idx in
                let seg = typed[idx]
                return MachOSegmentSummary(
                    name: decodeCString(seg.segname),
                    vmaddr: seg.vmaddr,
                    vmsize: seg.vmsize,
                    fileoff: seg.fileoff,
                    filesize: seg.filesize,
                    initprot: seg.initprot,
                    maxprot: seg.maxprot,
                    sectionCount: seg.nsects
                )
            }
        }

        let dylibs = decodeCStringArray(info.dylibs, count: Int(info.dylib_count), stride: Int(MC_MAX_PATH))
        let rpaths = decodeCStringArray(info.rpaths, count: Int(info.rpath_count), stride: Int(MC_MAX_PATH))

        return MachOInspectionSummary(
            path: path,
            isFat: info.is_fat,
            isArm64e: info.is_arm64e,
            isEncrypted: info.is_encrypted,
            hasChainedFixups: info.has_chained_fixups,
            hasDyldInfo: info.has_dyld_info,
            hasCodeSignature: info.has_code_signature,
            entryOffset: info.entry_offset,
            sliceOffset: info.slice_offset,
            sliceSize: info.slice_size,
            segments: segments,
            dylibs: dylibs,
            rpaths: rpaths
        )
    }

    public static func inspectDeb(data: Data) throws -> DebInspectionSummary {
        var layout = mc_deb_layout_t()
        let status = data.withUnsafeBytes { raw -> mc_status_t in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return MC_ERR_INVALID_ARG
            }
            return mc_deb_inspect(base, data.count, &layout)
        }
        guard status == MC_OK else {
            throw CoreBridgeError.coreStatus(status.rawValue, statusMessage(status))
        }

        return DebInspectionSummary(
            debianBinary: decodeCString(layout.debian_binary),
            controlMember: decodeCString(layout.control_member),
            controlOffset: layout.control_offset,
            controlSize: layout.control_size,
            controlCompression: compressionName(layout.control_comp),
            dataMember: decodeCString(layout.data_member),
            dataOffset: layout.data_offset,
            dataSize: layout.data_size,
            dataCompression: compressionName(layout.data_comp)
        )
    }

    public static func parseDebControl(_ text: String) throws -> InstalledPackage {
        var ctrl = mc_deb_control_t()
        let utf8 = Array(text.utf8)
        let status = utf8.withUnsafeBytes { raw -> mc_status_t in
            guard let ptr = raw.bindMemory(to: CChar.self).baseAddress else {
                return MC_ERR_INVALID_ARG
            }
            return mc_deb_parse_control(ptr, utf8.count, &ctrl)
        }
        guard status == MC_OK else {
            throw CoreBridgeError.coreStatus(status.rawValue, statusMessage(status))
        }
        return InstalledPackage(
            package: decodeCString(ctrl.package),
            version: decodeCString(ctrl.version),
            architecture: decodeCString(ctrl.architecture),
            maintainer: decodeCString(ctrl.maintainer),
            description: decodeCString(ctrl.description),
            status: "install ok installed"
        )
    }

    public static func extractUncompressedTar(_ tarData: Data, into destinationRoot: URL) throws -> UInt32 {
        var extracted: UInt32 = 0
        let status = tarData.withUnsafeBytes { raw -> mc_status_t in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return MC_ERR_INVALID_ARG
            }
            return mc_tar_extract_buffer(base, tarData.count, destinationRoot.path, &extracted)
        }
        guard status == MC_OK else {
            throw CoreBridgeError.coreStatus(status.rawValue, statusMessage(status))
        }
        return extracted
    }

    public static func executeGuestMachO(
        at path: String,
        arguments: [String],
        requireExecProt: Bool = true
    ) throws -> GuestExecutionReport {
        guard let binaryData = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            throw CoreBridgeError.readFailed(path)
        }

        let start = ContinuousClock.now
        let parsedSummary = try inspectMachO(at: path)
        if parsedSummary.dylibs.contains(where: { $0.contains("UIKit") || $0.contains("SwiftUI") }) {
            throw CoreBridgeError.coreStatus(
                MC_ERR_UIKIT_NESTED_MAIN.rawValue,
                "\(URL(fileURLWithPath: path).lastPathComponent) is a UIKit/SwiftUI .app bundle. Launch it from the Container tab instead of the CLI Process Inspector runner."
            )
        }
        mc_macho_set_search_context(path, nil)
        var loaded = mc_loaded_image_t()
        let loadStatus = binaryData.withUnsafeBytes { raw -> mc_status_t in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return MC_ERR_INVALID_ARG
            }
            return mc_macho_load_image(base, binaryData.count, requireExecProt, nil, nil, &loaded)
        }
        guard loadStatus == MC_OK else {
            throw CoreBridgeError.coreStatus(loadStatus.rawValue, statusMessage(loadStatus))
        }
        defer { mc_macho_unload_image(&loaded) }

        var argvStrings = [path] + arguments
        var cStrings: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings where ptr != nil {
                free(ptr)
            }
        }

        var execResult = mc_exec_result_t()
        let execStatus = cStrings.withUnsafeMutableBufferPointer { buf -> mc_status_t in
            mc_runtime_run_guest_main(&loaded, Int32(argvStrings.count), buf.baseAddress, &execResult)
        }

        let elapsed = durationMs(from: start.duration(to: .now))
        guard execStatus == MC_OK else {
            throw CoreBridgeError.coreStatus(execStatus.rawValue, statusMessage(execStatus))
        }

        let regions: [MemoryRegionSnapshot] = withUnsafeBytes(of: execResult.regions) { raw in
            let typed = raw.bindMemory(to: mc_mem_region_t.self)
            let count = min(Int(execResult.region_count), typed.count)
            return (0..<count).map { idx in
                let r = typed[idx]
                return MemoryRegionSnapshot(
                    name: decodeCString(r.name),
                    address: r.address,
                    size: r.size,
                    protectionMask: r.prot,
                    isJITExecutable: r.is_jit
                )
            }
        }

        return GuestExecutionReport(
            binaryPath: path,
            arguments: arguments,
            startedAt: .now,
            durationMs: elapsed,
            exitCode: execResult.exit_code,
            exitedViaTrap: execResult.exited_via_trap,
            fixupsApplied: loaded.fixups_applied,
            symbolsBound: loaded.symbols_bound,
            jitRXActive: loaded.jit_rx_active,
            regions: regions,
            output: "Guest exited with code \(execResult.exit_code)\(execResult.exited_via_trap ? " (trapped)" : "") in \(String(format: "%.2f", elapsed)) ms."
        )
    }

    private static func compressionName(_ comp: mc_compression_t) -> String {
        switch comp {
        case MC_COMP_GZIP: return "gzip"
        case MC_COMP_ZSTD: return "zstd"
        case MC_COMP_XZ: return "xz"
        case MC_COMP_LZMA: return "lzma"
        default: return "none"
        }
    }

    private static func decodeCString<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { raw in
            let bytes = raw.bindMemory(to: CChar.self)
            var nulIndex = bytes.count
            for i in 0..<bytes.count where bytes[i] == 0 {
                nulIndex = i
                break
            }
            let slice = bytes.prefix(nulIndex)
            return String(decoding: slice.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    private static func decodeCStringArray<T>(_ value: T, count: Int, stride: Int) -> [String] {
        guard count > 0, stride > 0 else { return [] }
        return withUnsafeBytes(of: value) { raw in
            var items: [String] = []
            items.reserveCapacity(count)
            let maxItems = min(count, raw.count / stride)
            for i in 0..<maxItems {
                let offset = i * stride
                let slice = raw[offset..<(offset + stride)]
                var nulIdx = stride
                for j in 0..<stride where slice[offset + j] == 0 {
                    nulIdx = j
                    break
                }
                let bytes = slice.prefix(nulIdx)
                let str = String(decoding: bytes, as: UTF8.self)
                if !str.isEmpty {
                    items.append(str)
                }
            }
            return items
        }
    }

    private static func durationMs(from duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15
    }
}
