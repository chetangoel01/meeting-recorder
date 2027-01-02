import SwiftUI
import UIKit

// What the screens share: white cards on a light grey page, and red for nothing
// but recording.
extension Color {
    // Behind cards. Neutral, unlike iOS's own, which is a little blue.
    static let page = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.04 : 0.955, alpha: 1)
    })

    static let card = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.11 : 1, alpha: 1)
    })
}

extension View {
    // Large letters need less room between them, and less between their lines.
    func pageTitle() -> some View {
        font(.title.bold())
            .tracking(-0.7)
            .lineSpacing(-2)
            .accessibilityAddTraits(.isHeader)
    }

    func settingsPage() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.page.ignoresSafeArea())
    }
}

enum NavigationLook {
    // The same for the titles that iOS draws.
    @MainActor
    static func apply() {
        UINavigationBar.appearance().largeTitleTextAttributes = [.kern: -0.9]
    }
}

// MARK: - Buttons

struct PressedStyle: ButtonStyle {
    var scale = 0.96
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// A button with words. The one that helps is black, or white in the dark.
struct PillStyle: ButtonStyle {
    enum Kind { case main, quiet }

    var kind = Kind.main
    var fillsWidth = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(foreground)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: fillsWidth ? 52 : 44)
            .background(background, in: .rect(cornerRadius: 26, style: .continuous))
            .contentShape(.rect(cornerRadius: 26, style: .continuous))
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch kind {
        case .main: Color(.systemBackground)
        case .quiet: .primary
        }
    }

    private var background: AnyShapeStyle {
        switch kind {
        case .main: AnyShapeStyle(.primary)
        case .quiet: AnyShapeStyle(.fill.tertiary)
        }
    }
}
