import SwiftUI
import UniformTypeIdentifiers

struct ContainerDashboardView: View {
    @Bindable var controller: ContainerController
    var onInspectBinary: (ContainerBinary) -> Void
    var onInspectApp: (InstalledAppRecord) -> Void

    @State private var showingImporter: Bool = false
    @State private var showingResetConfirm: Bool = false

    var body: some View {
        List {
            Section {
                JITStatusBanner(jitManager: controller.jitManager)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            }

            Section {
                ExpandableAppsSection(
                    apps: controller.installedApps,
                    isBusy: controller.isBusy,
                    onLaunchApp: { app in
                        controller.launchGuestApp(app)
                    },
                    onInspectApp: { app in
                        onInspectApp(app)
                    }
                )
            }

            Section("Container Rootfs") {
                LabeledContent("Guest Prefix", value: "/var/jb")
                    .font(.subheadline.monospaced())
                LabeledContent("Host Path", value: controller.jbRootPath)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                LabeledContent("Active Package Manager", value: controller.selectedPackageManager.displayName)
                LabeledContent("Installed Apps", value: "\(controller.installedApps.count)")
                    .monospacedDigit()
                LabeledContent("Installed Packages", value: "\(controller.installedPackages.count)")
                    .monospacedDigit()
            }

            Section("Package Managers (Switch / Add)") {
                ForEach(PackageManagerChoice.allCases) { pm in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(pm.displayName, systemImage: pm.systemImage)
                                .font(.subheadline.weight(.medium))
                            Text(pm.versionLabel)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if controller.selectedPackageManager == pm {
                            Text("Active")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        } else {
                            Button("Install") {
                                controller.installAdditionalPackageManager(pm)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(controller.isBusy)
                        }
                    }
                }
            }

            Section("CLI Binaries & Executables") {
                let cliBinaries = controller.containerBinaries.filter { !$0.isAppBundle }
                if cliBinaries.isEmpty {
                    ContentUnavailableView(
                        "No CLI Binaries in /var/jb",
                        systemImage: "terminal",
                        description: Text("Import an upstream .deb or arm64 Mach-O binary from Files, or run bootstrap.")
                    )
                } else {
                    ForEach(cliBinaries) { bin in
                        Button {
                            onInspectBinary(bin)
                        } label: {
                            HStack {
                                Image(systemName: "cpu")
                                    .foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bin.name)
                                        .font(.subheadline.monospaced().weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(bin.guestPath)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: Int64(bin.fileSize), countStyle: .file))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }

            Section("Actions") {
                Button {
                    showingImporter = true
                } label: {
                    Label("Import .deb or Mach-O Binary via Files", systemImage: "doc.badge.plus")
                }
                .disabled(controller.isBusy)

                Button(role: .destructive) {
                    showingResetConfirm = true
                } label: {
                    Label("Reset Container Rootfs", systemImage: "trash")
                }
                .disabled(controller.isBusy)
            }

            if !controller.logs.isEmpty {
                Section {
                    LiveLogConsoleView(logs: controller.logs, onClear: controller.clearLogs)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }
            }
        }
        .navigationTitle("Container")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await controller.refreshContainerInventory() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.data, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let first = urls.first {
                controller.importFile(from: first)
            }
        }
        .confirmationDialog(
            "Reset isolated /var/jb container?",
            isPresented: $showingResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Erase Rootfs", role: .destructive) {
                controller.resetContainer()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes all extracted Procursus files, packages, and binaries inside the app sandbox.")
        }
        #if canImport(UIKit)
        .fullScreenCover(isPresented: Binding(
            get: { controller.guestSurfaceHost.isPresentingGuest },
            set: { if !$0 { controller.guestSurfaceHost.detachGuestSurface() } }
        )) {
            if let guestVC = controller.guestSurfaceHost.activeGuestController {
                NavigationStack {
                    GuestSurfaceContainerView(guestController: guestVC)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(controller.guestSurfaceHost.activeGuestTitle ?? "Guest App")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close") {
                                    controller.guestSurfaceHost.detachGuestSurface()
                                }
                            }
                        }
                }
            }
        }
        #endif
        .task {
            controller.startWatchingInstalledApps()
            await controller.refreshContainerInventory()
        }
    }
}
