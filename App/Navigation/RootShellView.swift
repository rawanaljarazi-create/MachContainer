import SwiftUI

enum ShellTab: String, CaseIterable, Identifiable, Hashable {
    case container = "Container"
    case packages = "Packages"
    case inspector = "Inspector"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .container: return "shippingbox.and.arrow.backward"
        case .packages: return "list.bullet.rectangle"
        case .inspector: return "cpu"
        }
    }
}

struct RootShellView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Bindable var controller: ContainerController

    @State private var selectedTab: ShellTab = .container
    @State private var selectedBinaryPath: String = ""

    var body: some View {
        if !controller.isBootstrapped {
            FirstRunBootstrapView(controller: controller)
        } else {
            GeometryReader { proxy in
                if horizontalSizeClass == .regular && proxy.size.width >= 700 {
                    NavigationSplitView {
                        List(ShellTab.allCases, selection: Binding<ShellTab?>(
                            get: { selectedTab },
                            set: { if let tab = $0 { selectedTab = tab } }
                        )) { tab in
                            Label(tab.rawValue, systemImage: tab.systemImage)
                                .tag(tab)
                        }
                        .navigationTitle("MachContainer")
                    } detail: {
                        NavigationStack {
                            detailView(for: selectedTab)
                        }
                    }
                } else {
                    TabView(selection: $selectedTab) {
                        NavigationStack {
                            dashboardView
                        }
                        .tabItem { Label(ShellTab.container.rawValue, systemImage: ShellTab.container.systemImage) }
                        .tag(ShellTab.container)

                        NavigationStack {
                            InstalledPackagesView(controller: controller)
                        }
                        .tabItem { Label(ShellTab.packages.rawValue, systemImage: ShellTab.packages.systemImage) }
                        .tag(ShellTab.packages)

                        NavigationStack {
                            ProcessInspectorView(controller: controller, selectedBinaryPath: $selectedBinaryPath)
                        }
                        .tabItem { Label(ShellTab.inspector.rawValue, systemImage: ShellTab.inspector.systemImage) }
                        .tag(ShellTab.inspector)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var dashboardView: some View {
        ContainerDashboardView(
            controller: controller,
            onInspectBinary: { bin in
                selectedBinaryPath = bin.hostPath
                controller.inspectBinary(at: bin.hostPath)
                selectedTab = .inspector
            },
            onInspectApp: { app in
                selectedBinaryPath = app.executableHostPath
                controller.inspectBinary(at: app.executableHostPath)
                selectedTab = .inspector
            }
        )
    }

    @ViewBuilder
    private func detailView(for tab: ShellTab) -> some View {
        switch tab {
        case .container:
            dashboardView
        case .packages:
            InstalledPackagesView(controller: controller)
        case .inspector:
            ProcessInspectorView(controller: controller, selectedBinaryPath: $selectedBinaryPath)
        }
    }
}
