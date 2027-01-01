import SwiftUI
import UIKit

// What the screens share: white cards on a light grey page, colour for the
// folders, and red for nothing but recording.
extension Color {
    // A step lighter than the page in the dark, where a shadow shows nothing.
    // Sheets are lighter there than the screen below them.
    static let surface = Color(uiColor: UIColor { traits in
        guard traits.userInterfaceStyle == .dark else { return .white }
        return UIColor(white: traits.userInterfaceLevel == .elevated ? 0.17 : 0.1, alpha: 1)
    })

    // Behind cards. Neutral, unlike iOS's own, which is a little blue.
    static let page = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.04 : 0.955, alpha: 1)
    })

    static let card = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 0.11 : 1, alpha: 1)
    })
}

// A fine edge and a soft shadow.
struct RaisedSurface<Outline: InsettableShape>: View {
    let outline: Outline

    var body: some View {
        outline
            .fill(
                Color.surface
                    .shadow(.drop(color: .black.opacity(0.04), radius: 1, y: 1))
                    .shadow(.drop(color: .black.opacity(0.06), radius: 10, y: 4))
            )
            .overlay { outline.strokeBorder(.primary.opacity(0.09), lineWidth: 1) }
    }
}

extension View {
    func raised() -> some View {
        background { RaisedSurface(outline: .rect(cornerRadius: 22, style: .continuous)) }
    }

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
