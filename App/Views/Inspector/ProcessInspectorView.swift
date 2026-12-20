import SwiftUI

struct ProcessInspectorView: View {
    @Bindable var controller: ContainerController
    @Binding var selectedBinaryPath: String

    @State private var argumentsText: String = ""

    var body: some View {
        List {
            Section {
                JITStatusBanner(jitManager: controller.jitManager)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            Section("Target Mach-O Binary") {
                TextField("/var/jb/usr/bin/... or host path", text: $selectedBinaryPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption.monospaced())

                TextField("Arguments (space-separated, optional)", text: $argumentsText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.caption.monospaced())

                HStack(spacing: 10) {
                    Button {
                        let resolved = resolvePath(selectedBinaryPath)
                        controller.inspectBinary(at: resolved)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.text.magnifyingglass")
                            Text("Inspect")
                        }
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(selectedBinaryPath.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button {
                        let resolved = resolvePath(selectedBinaryPath)
                        let args = argumentsText
                            .split(whereSeparator: \.isWhitespace)
                            .map(String.init)
                        controller.runGuestBinary(at: resolved, arguments: args)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "play.fill")
                                .foregroundStyle(.white)
                            Text("Run (JIT)")
                                .foregroundStyle(.white)
                        }
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)
                    .controlSize(.regular)
                    .disabled(
                        controller.isBusy ||
                        selectedBinaryPath.trimmingCharacters(in: .whitespaces).isEmpty
                    )
                }

                if let err = controller.lastErrorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if let info = controller.inspectedMachO {
                Section("Mach-O Header & Compatibility") {
                    LabeledContent("Slice", value: info.isArm64e ? "arm64e (PAC — Unsupported)" : (info.isFat ? "FAT -> arm64" : "Thin arm64"))
                        .foregroundStyle(info.isArm64e ? .red : .primary)
                    LabeledContent("Encryption", value: info.isEncrypted ? "FairPlay Encrypted" : "Unencrypted")
                        .foregroundStyle(info.isEncrypted ? .red : .green)
                    LabeledContent("Fixups", value: info.hasChainedFixups ? "LC_DYLD_CHAINED_FIXUPS" : (info.hasDyldInfo ? "LC_DYLD_INFO_ONLY" : "None"))
                        .font(.caption.monospaced())
                    LabeledContent("Entry Offset", value: String(format: "0x%llX", info.entryOffset))
                        .font(.caption.monospaced())
                    LabeledContent("Code Signature", value: info.hasCodeSignature ? "Present" : "Unsigned")
                }

                Section("Segments (\(info.segments.count))") {
                    if !info.segments.isEmpty {
                        MetalMemoryMapView(segments: info.segments)
                            .padding(.vertical, 4)
                    }
                    ForEach(info.segments) { seg in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(seg.name)
                                    .font(.subheadline.monospaced().weight(.semibold))
                                Text(String(format: "vm 0x%llX (%llu B) · %u sects", seg.vmaddr, seg.vmsize, seg.sectionCount))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(seg.protString)
                                .font(.caption.monospaced().weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                    }
                }

                Section("Linked Dylibs (\(info.dylibs.count))") {
                    if info.dylibs.isEmpty {
                        Text("No LC_LOAD_DYLIB entries.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(info.dylibs, id: \.self) { dylib in
                            Text(dylib)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            if let report = controller.lastExecutionReport {
                Section("Last Guest Execution") {
                    LabeledContent("Exit Code", value: "\(report.exitCode)\(report.exitedViaTrap ? " (trapped)" : "")")
                        .monospacedDigit()
                    LabeledContent("Duration", value: String(format: "%.2f ms", report.durationMs))
                        .monospacedDigit()
                    LabeledContent("Fixups / Symbols", value: "\(report.fixupsApplied) / \(report.symbolsBound)")
                        .monospacedDigit()
                    LabeledContent("JIT RX Active", value: report.jitRXActive ? "Yes" : "No")

                    if !report.regions.isEmpty {
                        MetalMemoryMapView(regions: report.regions)
                            .padding(.vertical, 4)
                        ForEach(report.regions) { region in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(region.name)
                                        .font(.caption.monospaced().weight(.semibold))
                                    Text(String(format: "0x%llX · %llu B", region.address, region.size))
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(region.isJITExecutable ? "\(region.protString) · JIT" : region.protString)
                                    .font(.caption2.monospaced().weight(.semibold))
                                    .foregroundStyle(region.isJITExecutable ? .orange : .secondary)
                            }
                        }
                    }
                }
            }

            Section {
                LiveLogConsoleView(logs: controller.logs, onClear: controller.clearLogs)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Process Inspector")
    }

    private func resolvePath(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/var/jb"),
           let translated = try? CoreBridge.translateGuestPath(trimmed, containerRoot: controller.containerRoot) {
            return translated
        }
        return trimmed
    }
}
