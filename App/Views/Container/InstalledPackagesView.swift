import SwiftUI

struct InstalledPackagesView: View {
    let controller: ContainerController
    @State private var searchText: String = ""

    private var filteredPackages: [InstalledPackage] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return controller.installedPackages }
        return controller.installedPackages.filter {
            $0.package.localizedCaseInsensitiveContains(query) ||
            $0.description.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            if filteredPackages.isEmpty {
                ContentUnavailableView(
                    "No dpkg Packages Registered",
                    systemImage: "shippingbox",
                    description: Text("Packages extracted from real upstream .deb archives appear here from /var/jb/var/lib/dpkg/status.")
                )
            } else {
                ForEach(filteredPackages) { pkg in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(pkg.package)
                                .font(.headline.monospaced())
                            Spacer()
                            Text(pkg.version)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if !pkg.description.isEmpty {
                            Text(pkg.description)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        HStack(spacing: 8) {
                            Text(pkg.architecture)
                                .font(.caption2.monospaced())
                                .foregroundStyle(Color.accentColor)
                            if !pkg.maintainer.isEmpty {
                                Text(pkg.maintainer)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .searchable(text: $searchText, prompt: "Filter dpkg packages")
        .navigationTitle("Packages")
        .refreshable {
            await controller.refreshContainerInventory()
        }
    }
}
