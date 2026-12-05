import SwiftUI

struct ConsoleView: View {
    @ObservedObject var session: RunSession
    @Binding var expanded: Bool
    var onSelectLocation: (String) -> Void = { _ in }
    var onFix: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    Label("Console", systemImage: expanded ? "chevron.down" : "chevron.up")
                        .font(.subheadline.weight(.semibold))
                }
                if !session.errors.isEmpty {
                    Text("\(session.errors.count)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.red, in: Capsule())
                        .foregroundStyle(.white)
                        .accessibilityLabel("\(session.errors.count) errors")
                }
                Spacer()
                if let onFix, !session.errors.isEmpty {
                    Button(action: onFix) { Label("Fix", systemImage: "sparkles") }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                Button("Clear") { session.clear() }
                    .font(.subheadline)
                    .disabled(session.entries.isEmpty)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)

            if expanded {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(session.entries) { entry in
                                ConsoleRow(entry: entry, onSelectLocation: onSelectLocation).id(entry.id)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                    }
                    .onChange(of: session.entries.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                }
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }
}

private struct ConsoleRow: View {
    let entry: ConsoleEntry
    var onSelectLocation: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon).foregroundStyle(color).imageScale(.small)
                Text(entry.message)
                    .foregroundStyle(entry.level == .system ? .secondary : .primary)
                    .textSelection(.enabled)
            }
            if let location = entry.location {
                Button { onSelectLocation(location) } label: {
                    Text(location).underline()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.leading, 20)
                .accessibilityHint("Opens this line in the editor")
            }
        }
        .font(.system(.caption, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var icon: String {
        switch entry.level {
        case .error: return "xmark.octagon.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .info: return "info.circle"
        case .debug: return "ant"
        case .system: return "play.circle"
        case .log: return "chevron.right"
        }
    }

    private var color: Color {
        switch entry.level {
        case .error: return .red
        case .warn: return .orange
        case .info: return .blue
        default: return .secondary
        }
    }
}
