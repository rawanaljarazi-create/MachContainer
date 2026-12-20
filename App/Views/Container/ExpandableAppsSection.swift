import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ExpandableAppsSection: View {
    let apps: [InstalledAppRecord]
    let isBusy: Bool
    var onLaunchApp: (InstalledAppRecord) -> Void
    var onInspectApp: (InstalledAppRecord) -> Void

    @State private var isExpanded: Bool = true
    @State private var filterText: String = ""

    private var visibleApps: [InstalledAppRecord] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return apps }
        return apps.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) ||
            $0.bundleIdentifier.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if apps.count > 4 {
                TextField("Filter installed apps", text: $filterText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
            }

            if visibleApps.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(apps.isEmpty ? "No container apps installed yet." : "No apps match \"\(filterText)\".")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if apps.isEmpty {
                        Text("Any .app installed into /var/jb/Applications via Sileo, Zebra, Irisin, dpkg, or Files appears here automatically.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 6)
            } else {
                ForEach(visibleApps) { app in
                    HStack(spacing: 12) {
                        appIconView(for: app)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(app.displayName)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("v\(app.version)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 6) {
                                Text(app.bundleIdentifier)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if app.isArm64eOnly {
                                    Text("arm64e")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.red)
                                }
                            }
                        }

                        Spacer()

                        Button {
                            onInspectApp(app)
                        } label: {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.body)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .accessibilityLabel("Inspect \(app.displayName)")

                        Button {
                            onLaunchApp(app)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "play.fill")
                                    .foregroundStyle(.white)
                                Text("Open")
                                    .foregroundStyle(.white)
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .controlSize(.regular)
                        .disabled(isBusy || app.isArm64eOnly)
                    }
                    .padding(.vertical, 6)
                }
            }
        } label: {
            HStack {
                Label("Installed Apps", systemImage: "square.grid.2x2.fill")
                    .font(.headline)
                Spacer()
                Text("\(apps.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
        }
        .onChange(of: apps.count) { oldCount, newCount in
            if newCount > oldCount {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded = true
                }
            }
        }
    }

    @ViewBuilder
    private func appIconView(for app: InstalledAppRecord) -> some View {
        #if canImport(UIKit)
        if let iconPath = app.iconHostPath, let uiImage = UIImage(contentsOfFile: iconPath) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else {
            placeholderIcon
        }
        #else
        placeholderIcon
        #endif
    }

    private var placeholderIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: 52, height: 52)
            Image(systemName: "app.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
        }
    }
}
