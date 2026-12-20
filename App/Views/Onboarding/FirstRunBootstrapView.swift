import SwiftUI

struct FirstRunBootstrapView: View {
    @Bindable var controller: ContainerController
    @State private var showAdvancedURLs: Bool = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerSection

                    JITStatusBanner(jitManager: controller.jitManager)

                    packageManagerPickerSection

                    DisclosureGroup("Custom Upstream URLs (Optional)", isExpanded: $showAdvancedURLs) {
                        VStack(spacing: 10) {
                            TextField(
                                "Procursus bootstrap URL (default: apt.procurs.us)",
                                text: $controller.customBootstrapURLText
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.caption.monospaced())
                            .padding(10)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            TextField(
                                "Direct \(controller.selectedPackageManager.displayName) .deb URL (optional)",
                                text: $controller.customDebURLText
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.caption.monospaced())
                            .padding(10)
                            .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .padding(.top, 8)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if controller.isBusy || controller.bootstrapPhase != .idle {
                        progressSection
                    }

                    if let error = controller.lastErrorMessage {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    actionButtons

                    if !controller.logs.isEmpty {
                        LiveLogConsoleView(logs: controller.logs, onClear: controller.clearLogs)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Container Setup")
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Procursus Rootless Bootstrap")
                .font(.title2.weight(.bold))
            Text("Choose the real upstream package manager to install into your isolated `/var/jb` container. You can switch or install additional package managers later.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var packageManagerPickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Package Manager")
                .font(.headline)

            ForEach(PackageManagerChoice.allCases) { pm in
                let isSelected = controller.selectedPackageManager == pm
                Button {
                    controller.selectedPackageManager = pm
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: pm.systemImage)
                            .font(.title2)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .frame(width: 32)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(pm.displayName)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(pm.bundleIdentifier)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Text(pm.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }

                        Spacer()

                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .padding(14)
                    .background(
                        Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .disabled(controller.isBusy)
            }
        }
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(controller.bootstrapPhase.displayTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(Int(controller.bootstrapProgress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: controller.bootstrapProgress, total: 1.0)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                controller.startBootstrap()
            } label: {
                HStack {
                    if controller.isBusy {
                        ProgressView()
                            .tint(.white)
                            .padding(.trailing, 6)
                    }
                    Text(controller.isBusy ? "Bootstrapping..." : "Install Procursus + \(controller.selectedPackageManager.displayName)")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .disabled(controller.isBusy)

            Button("Prepare Empty /var/jb Rootfs & Skip Download") {
                do {
                    let path = try CoreBridge.prepareRootfs(containerRoot: controller.containerRoot)
                    controller.appendLog(.success, "Prepared empty rootless skeleton at \(path)")
                    controller.isBootstrapped = true
                } catch {
                    controller.appendLog(.error, error.localizedDescription)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .disabled(controller.isBusy)
        }
    }
}
