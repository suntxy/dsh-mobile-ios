import SwiftUI

// MARK: - Pill

struct Pill: View {
    var text: String
    var tone: Tone = .neutral
    var icon: String? = nil
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(Font.dshScaled(size: 10, weight: .semibold))
            }
            Text(text).font(Font.dshScaled(size: 11, weight: .semibold))
        }
        .foregroundStyle(tone.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(filled ? tone.color.opacity(0.22) : tone.bg))
        .overlay(Capsule().stroke(tone.stroke, lineWidth: 0.8))
        .fixedSize()
    }
}

/// Global motion switch: UI-testing runs pass `-uitest-static` so infinite (repeatForever)
/// animations do not keep the app from becoming idle for accessibility queries / taps.
enum AppMotion {
    static let enabled: Bool = !ProcessInfo.processInfo.arguments.contains("-uitest-static")
}

struct StatusDot: View {
    var color: Color
    var pulsing: Bool = false
    @State private var pulse = false

    var body: some View {
        ZStack {
            if pulsing && AppMotion.enabled {
                Circle().fill(color.opacity(0.35)).frame(width: 16, height: 16)
                    .scaleEffect(pulse ? 1.25 : 0.6)
                    .opacity(pulse ? 0.1 : 0.8)
                    .animation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true), value: pulse)
            }
            Circle().fill(color).frame(width: 7, height: 7)
        }
        .frame(width: 16, height: 16)
        .onAppear { if pulsing { pulse = true } }
    }
}

// MARK: - Buttons

/// Minimal haptic vocabulary (P0/P1: light taps and answer actions; expanded in P2).
enum Haptics {
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func soft() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

struct PrimaryButton: View {
    var title: String
    var icon: String? = nil
    var tone: Tone = .accent
    var enabled: Bool = true
    var loading: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if loading {
                    ProgressView().controlSize(.small).tint(Palette.onAccent)
                } else if let icon {
                    Image(systemName: icon).font(Font.dshScaled(size: 13, weight: .semibold))
                }
                Text(title).font(Font.dshScaled(size: 15, weight: .semibold))
            }
            .foregroundStyle(tone == .neutral ? Palette.text : Palette.onAccent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(fillColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(tone == .neutral ? Palette.line2 : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle())
        .disabled(!enabled || loading)
        .opacity(enabled ? 1 : 0.45)
    }

    private var fillColor: Color {
        switch tone {
        case .accent: return Palette.accent
        case .green: return Palette.green.opacity(0.92)
        case .amber: return Palette.amber.opacity(0.92)
        case .red: return Palette.red.opacity(0.16)
        case .purple: return Palette.purple.opacity(0.85)
        case .neutral: return Palette.surface2
        }
    }
}

struct GhostButton: View {
    var title: String
    var icon: String? = nil
    var tone: Tone = .neutral
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(Font.dshScaled(size: 12, weight: .semibold)) }
                Text(title).font(Font.dshScaled(size: 13, weight: .semibold))
            }
            .foregroundStyle(tone == .neutral ? Palette.text : tone.color)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tone == .neutral ? Palette.surface2 : tone.bg))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(tone == .neutral ? Palette.line : tone.stroke, lineWidth: 0.8))
        }
        .buttonStyle(PressableStyle())
    }
}

// MARK: - Card container

struct Card<Content: View>: View {
    var padding: CGFloat = 14
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Palette.line, lineWidth: 1)
            )
    }
}

struct SectionHeader: View {
    var title: String
    var trailing: String? = nil

    var body: some View {
        HStack {
            Text(title)
                .font(Font.dshScaled(size: 12, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Palette.faint)
            Spacer()
            if let trailing {
                Text(trailing).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: - Flow layout (chips wrap)

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for sv in subviews {
            let size = sv.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: max(maxX, 0), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for sv in subviews {
            let size = sv.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            sv.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Toast

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var tone: Tone = .neutral
    var icon: String? = nil
}

/// In-app banner for a fired scheduled task. Kept separate from `AppState.toast` so it does
/// not overwrite an action toast such as "已立即运行" when the host's schedule callback lands.
struct ScheduledNotice: Identifiable, Equatable {
    let id = UUID()
    var text: String
    var sessionId: String
}

struct ToastBanner: View {
    var toast: ToastMessage

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(Font.dshScaled(size: 12, weight: .semibold))
                .foregroundStyle(toast.tone == .neutral ? Palette.accentInk : toast.tone.color)
            Text(toast.text)
                .font(Font.dshScaled(size: 13, weight: .medium))
                .foregroundStyle(Palette.text)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule(style: .continuous)
                .fill(Palette.surface3)
                .shadow(color: Palette.shadow, radius: 16, y: 6)
        )
        .overlay(Capsule(style: .continuous).stroke(Palette.line2, lineWidth: 0.8))
        .padding(.horizontal, 24)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var iconName: String {
        if let icon = toast.icon { return icon }
        switch toast.tone {
        case .green: return "checkmark.circle.fill"
        case .red: return "xmark.octagon.fill"
        case .amber: return "exclamationmark.triangle.fill"
        case .purple: return "sparkles"
        default: return "info.circle.fill"
        }
    }
}

// MARK: - Activity (share) sheet

struct ActivityView: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Misc small views

struct KeyValueRow: View {
    var key: String
    var value: String
    var mono: Bool = false

    var body: some View {
        HStack(alignment: .top) {
            Text(key).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.muted)
            Spacer(minLength: 12)
            Text(value)
                .font(mono ? Typo.mono(12) : Font.dshScaled(size: 13, weight: .medium))
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}

struct EmptyHint: View {
    var icon: String
    var title: String
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(Font.dshScaled(size: 26, weight: .light)).foregroundStyle(Palette.faint)
            Text(title).font(Font.dshScaled(size: 14, weight: .medium)).foregroundStyle(Palette.muted)
            if let detail {
                Text(detail).font(Font.dshScaled(size: 12)).foregroundStyle(Palette.faint).multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

struct ErrorBanner: View {
    var text: String
    var onRetry: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(Font.dshScaled(size: 12)).foregroundStyle(Palette.red)
            Text(text).font(Font.dshScaled(size: 13)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let onRetry {
                Button(L10n.t("重试"), action: onRetry).font(Font.dshScaled(size: 12, weight: .semibold)).foregroundStyle(Palette.accentInk)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.red.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.red.opacity(0.35), lineWidth: 0.8))
    }
}
