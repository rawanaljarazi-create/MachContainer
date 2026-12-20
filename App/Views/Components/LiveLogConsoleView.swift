import SwiftUI

struct LiveLogConsoleView: View {
    let logs: [LogEntry]
    var onClear: (() -> Void)? = nil

    private var exportText: String {
        logs.map { entry in
            "[\(entry.timestamp.formatted(date: .omitted, time: .standard))] [\(entry.level.rawValue)] \(entry.message)"
        }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Runtime & Bootstrap Log", systemImage: "terminal")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !logs.isEmpty {
                    ShareLink(item: exportText) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.caption)
                    }
                    if let onClear {
                        Button(action: onClear) {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                        .accessibilityLabel("Clear logs")
                    }
                }
            }

            if logs.isEmpty {
                Text("No runtime output yet.")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(logs) { entry in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(entry.level.rawValue)
                                        .font(.caption2.monospaced().weight(.bold))
                                        .foregroundStyle(color(for: entry.level))
                                        .frame(width: 44, alignment: .leading)

                                    Text(entry.message)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.primary)
                                        .textSelection(.enabled)
                                }
                                .id(entry.id)
                            }
                        }
                        .padding(10)
                    }
                    .frame(minHeight: 140, maxHeight: 240)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onChange(of: logs.count) { _, _ in
                        if let last = logs.last {
                            withAnimation(.easeOut(duration: 0.15)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func color(for level: LogLevel) -> Color {
        switch level {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error, .stderr: return .red
        case .stdout: return .primary
        }
    }
}
