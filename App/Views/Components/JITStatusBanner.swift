import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct JITStatusBanner: View {
    @Environment(\.scenePhase) private var scenePhase
    let jitManager: JITStatusManager

    @State private var isActivating: Bool = false
    @State private var copiedNotice: String? = nil

    private var statusColor: Color {
        switch jitManager.status {
        case .enabled: return .green
        case .waitingForStikJIT: return .orange
        case .missingEntitlement, .unsupportedPlatform: return .red
        }
    }

    private var statusTitle: String {
        switch jitManager.status {
        case .enabled: return "StikJIT Active (CS_DEBUGGED)"
        case .waitingForStikJIT: return "StikJIT Not Attached"
        case .missingEntitlement: return "Missing get-task-allow"
        case .unsupportedPlatform: return "Non-iOS Platform"
        }
    }

    private var statusSubtitle: String {
        switch jitManager.status {
        case .enabled:
            return "Flags \(jitManager.formattedFlagsHex) · W^X \(jitManager.wxWriteProtectSupported ? "Ready" : "Unavailable")"
        case .waitingForStikJIT:
            return "Flags \(jitManager.formattedFlagsHex) · Required before executing guest arm64 binaries"
        case .missingEntitlement:
            return "Re-sign with a Development cert via SideStore or AltStore"
        case .unsupportedPlatform:
            return "csops(CS_OPS_STATUS) requires Darwin/iOS"
        }
    }

    private var activeFeedback: String? {
        copiedNotice ?? jitManager.lastActivationMessage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: jitManager.isJITEnabled ? "bolt.shield.fill" : "exclamationmark.shield.fill")
                    .font(.title2)
                    .foregroundStyle(statusColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.subheadline.weight(.semibold))
                    Text(statusSubtitle)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !jitManager.isJITEnabled && jitManager.status == .waitingForStikJIT {
                    Button {
                        isActivating = true
                        copiedNotice = nil
                        Task {
                            _ = await jitManager.requestStikJITActivation()
                            isActivating = false
                        }
                    } label: {
                        if isActivating {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                        } else {
                            Text("Enable JIT")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(isActivating)
                } else {
                    Button {
                        copiedNotice = nil
                        jitManager.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Refresh JIT status")
                }
            }

            if let feedback = activeFeedback, !jitManager.isJITEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text(feedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    #if canImport(UIKit)
                    HStack {
                        Spacer()
                        Button {
                            UIPasteboard.general.string = Bundle.main.bundleIdentifier ?? "dev.hashem.MachContainer"
                            copiedNotice = "Copied bundle ID. Open StikDebug / StikJIT and attach to MachContainer."
                        } label: {
                            Label("Copy Bundle ID", systemImage: "doc.on.doc")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    #endif
                }
            }
        }
        .padding(12)
        .background(statusColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(statusColor.opacity(0.28), lineWidth: 1)
        )
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                jitManager.refresh()
                if jitManager.isJITEnabled {
                    copiedNotice = nil
                }
            }
        }
    }
}
