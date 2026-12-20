import SwiftUI

struct JITStatusBanner: View {
    let jitManager: JITStatusManager

    @State private var isActivating: Bool = false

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

    var body: some View {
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
                    Task {
                        _ = await jitManager.requestStikJITActivation()
                        isActivating = false
                    }
                } label: {
                    if isActivating {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Enable JIT")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isActivating)
            } else {
                Button {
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
        .padding(12)
        .background(statusColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(statusColor.opacity(0.28), lineWidth: 1)
        )
    }
}
