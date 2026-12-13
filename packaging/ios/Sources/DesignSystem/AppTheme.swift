import SwiftUI
import UIKit

enum AppTheme {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.941, green: 0.353, blue: 0.314, alpha: 1)
            : UIColor(red: 0.851, green: 0.275, blue: 0.243, alpha: 1)
    })
    static let canvas = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let desk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.075, alpha: 1) : .systemGray6
    })
    static let paperBorder = Color.primary.opacity(0.08)
    static let title = Font.headline
    static let detail = Font.footnote
    static let metric = Font.footnote.monospacedDigit()
    static let reading = Font.system(.body, design: .serif)

    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    enum Radius {
        static let thumbnail: CGFloat = 12
        static let card: CGFloat = 16
        static let floating: CGFloat = 24
    }
}

struct AdaptiveGlass: ViewModifier {
    var interactive = true
    var capsule = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: capsule ? 1_000 : AppTheme.Radius.floating)
        if reduceTransparency {
            content.background(AppTheme.card, in: shape)
                .overlay { shape.strokeBorder(AppTheme.paperBorder) }
        } else if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
                .overlay { shape.strokeBorder(AppTheme.paperBorder) }
                .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
        }
    }
}

struct FloatingControls<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: AppTheme.Space.sm, content: content)
        } else {
            content()
        }
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let title: String
    var symbol = "checkmark.circle.fill"
}

struct ToastBanner: View {
    let message: ToastMessage

    var body: some View {
        Label(message.title, systemImage: message.symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, AppTheme.Space.lg)
            .padding(.vertical, AppTheme.Space.md)
            .background(AppTheme.card, in: Capsule())
            .overlay { Capsule().strokeBorder(AppTheme.paperBorder) }
            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
            .accessibilityElement(children: .combine)
            .allowsHitTesting(false)
    }
}

private struct ToastOverlay: ViewModifier {
    @Binding var message: ToastMessage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            overlay(content).sensoryFeedback(.success, trigger: message?.id) { _, value in value != nil }
        } else {
            overlay(content)
        }
    }

    private func overlay(_ content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let message {
                ToastBanner(message: message)
                    .padding(.horizontal, AppTheme.Space.lg)
                    .padding(.top, AppTheme.Space.sm)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .task(id: message.id) {
                        UIAccessibility.post(notification: .announcement, argument: message.title)
                        try? await Task.sleep(nanoseconds: 2_600_000_000)
                        if !Task.isCancelled { self.message = nil }
                    }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: message)
    }
}

extension View {
    func toast(_ message: Binding<ToastMessage?>) -> some View {
        modifier(ToastOverlay(message: message))
    }
}

struct DockAction: View {
    let title: String
    let symbol: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: AppTheme.Space.xs) {
                Image(systemName: symbol).font(.body.weight(.semibold))
                Text(title).font(.caption2.weight(.semibold))
            }
            .foregroundStyle(active ? AppTheme.accent : Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, AppTheme.Space.xs)
            .frame(minWidth: 52, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct DocumentPlaceholder: View {
    var symbol = "doc"

    var body: some View {
        Image(systemName: symbol)
            .font(.title3.weight(.light))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}
