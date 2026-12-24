import Foundation

// The shape of the top of the screen the overlay sits on, measured rather
// than assumed: notch widths differ between MacBook models (59 pt on an M5
// Pro MacBook Pro, about 185 pt on earlier ones), and a Mac mini, an iMac or
// an external display has no camera housing at all.
struct NotchGeometry: Equatable {
    // How the overlay meets the top of this screen.
    enum Style: Equatable {
        // OLED MacBook Pros: the camera is a small pill floating below the
        // top edge. Every state is a floating capsule around it, never
        // attached to the edge.
        case pill
        // Classic notch: states hang from the top edge, merged with it.
        case notch
        // No camera housing (Mac mini, iMac, external display): a floating
        // capsule just below the menu bar, so no menu bar item is covered.
        case none
    }

    // Width of the camera housing the wings must keep clear; 0 without one.
    var housingWidth: CGFloat
    // How far the housing reaches down; the shape at rest matches it exactly.
    var housingHeight: CGFloat
    // Height of the band the overlay joins: the housing or the menu bar,
    // whichever reaches lower, so expanded states end flush with the menu bar.
    var height: CGFloat
    // Without a housing: a slim one-line capsule inside the menu bar instead
    // of the full capsule below it. Previewed with `--notch-style inline`.
    var inlineBar = false

    var hasHousing: Bool { housingWidth > 0 }

    // A housing this narrow is the OLED camera pill rather than a notch.
    var isCameraPill: Bool { hasHousing && housingWidth < 120 }

    var style: Style {
        if !hasHousing { return .none }
        return isCameraPill ? .pill : .notch
    }

    var floats: Bool { style != .notch }

    // Clearance between the housing and the wing content, so nothing sits
    // under the camera's rounded edge.
    static let housingClearance: CGFloat = 10
    // Without a housing the wings meet with a small gap in the middle.
    static let seamGap: CGFloat = 14

    var centerGap: CGFloat {
        hasHousing ? housingWidth + 2 * Self.housingClearance : Self.seamGap
    }

    // While audio is being captured, macOS 27 draws its screen-recording
    // indicator as a wider capsule around the OLED camera pill, above every
    // app. Content stays clear of it rather than sliding underneath.
    // Measured on an M5 Pro: x 699.5–819 around a pill centred at 756, so
    // up to 63 pt either side of centre, plus a little clearance.
    static let captureIndicatorHalfWidth: CGFloat = 63
    static let captureIndicatorClearance: CGFloat = 6
    static var captureGap: CGFloat { 2 * (captureIndicatorHalfWidth + captureIndicatorClearance) }

    func centerGap(for moment: LiveMoment?) -> CGFloat {
        guard isCameraPill, moment?.isCapturing == true else { return centerGap }
        return max(centerGap, Self.captureGap)
    }

    var widestCenterGap: CGFloat {
        isCameraPill ? max(centerGap, Self.captureGap) : centerGap
    }

    // The camera pill floats a little below the top edge; the shape at rest
    // sits exactly on it and every other state floats just around it.
    static let pillTopInset: CGFloat = 8
    static let floatingTopInset: CGFloat = 4
    // Height of a floating capsule's body: room for two lines of text and
    // 26 pt controls, and deep enough to enclose the camera pill.
    static let floatingBodyHeight: CGFloat = 39
    // Gap between the menu bar and the capsule on a screen with no housing.
    static let belowMenuBarGap: CGFloat = 6
    // A one-line capsule that fits a 24 pt menu bar with a point to spare
    // above and below.
    static let inlineBodyHeight: CGFloat = 22

    static let fallback = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 32)
}

// Sizes for each moment. Without one (nil) the shape rests on the camera
// housing, where it can't be seen; it only passes through that size on its
// way in and out.
enum NotchLayout {
    // Each state is the measured centre gap plus a wing on either side, so
    // content always hugs the housing on whichever Mac this runs on. A wing
    // is only as wide as its content (control 26 pt, spacing 5–7 pt, 10 pt
    // inset), in Dynamic Island proportions.
    static func wingWidth(for moment: LiveMoment?, tucked: Bool, pastFirstHour: Bool = false) -> CGFloat {
        switch moment {
        case nil: return 0
        case .question, .cannotRecord: return 140
        case .starting, .saving: return 100
        // "1:02:05" needs more room than "9:41", and a third symbol more
        // than two.
        case let .recording(_, sides):
            if tucked { return pastFirstHour ? 68 : 54 }
            return (pastFirstHour ? 86 : 72) + (sides.callAudio.hasProblem ? 31 : 0)
        case .callEnded: return 112
        case .saved: return 104
        }
    }

    static let widestWing: CGFloat = 140
    // Room around the shape.
    static let shadowMargin: CGFloat = 16

    // Transparent space above the shape's body. Anchored states have none;
    // floating ones leave the band above them to the screen.
    static func topInset(for moment: LiveMoment?, geometry: NotchGeometry) -> CGFloat {
        switch geometry.style {
        case .notch: return 0
        case .pill: return moment == nil ? NotchGeometry.pillTopInset : NotchGeometry.floatingTopInset
        case .none:
            return geometry.inlineBar
                ? (geometry.height - NotchGeometry.inlineBodyHeight) / 2
                : geometry.height + NotchGeometry.belowMenuBarGap
        }
    }

    // The panel holds every state at once, so the shape can morph inside it.
    static func canvasSize(geometry: NotchGeometry) -> CGSize {
        let tallest: CGFloat
        switch geometry.style {
        case .notch: tallest = max(geometry.height + 6, 38)
        case .pill: tallest = max(geometry.housingHeight, NotchGeometry.floatingTopInset + NotchGeometry.floatingBodyHeight)
        case .none:
            tallest = geometry.inlineBar
                ? geometry.height
                : geometry.height + NotchGeometry.belowMenuBarGap + NotchGeometry.floatingBodyHeight
        }
        return CGSize(
            width: geometry.widestCenterGap + 2 * (widestWing + 40) + 2 * shadowMargin,
            height: tallest + shadowMargin
        )
    }

    // The shape's frame from the top of the screen, including any
    // transparent top inset. Only a running recording tucks.
    static func size(
        for moment: LiveMoment?,
        tucked: Bool,
        geometry: NotchGeometry,
        pastFirstHour: Bool = false
    ) -> CGSize {
        let isTucked = tucked && moment?.canTuck == true
        var wing = wingWidth(for: moment, tucked: isTucked, pastFirstHour: pastFirstHour)
        // Title and detail sit side by side in the menu bar, so the wings
        // need more room.
        if geometry.inlineBar, !isTucked, moment != nil { wing += 40 }
        let width = moment == nil
            ? (geometry.hasHousing ? geometry.housingWidth : geometry.centerGap)
            : geometry.centerGap(for: moment) + 2 * wing

        let height: CGFloat
        switch geometry.style {
        case .notch:
            if moment == nil {
                height = geometry.housingHeight
            } else if isTucked {
                height = max(geometry.housingHeight + 3, 30)
            } else {
                height = max(geometry.height, 38)
            }
        case .pill:
            height = moment == nil
                ? geometry.housingHeight
                : NotchGeometry.floatingTopInset + NotchGeometry.floatingBodyHeight
        case .none:
            let body = geometry.inlineBar ? NotchGeometry.inlineBodyHeight : NotchGeometry.floatingBodyHeight
            height = topInset(for: moment, geometry: geometry) + (moment == nil ? 0 : body)
        }
        return CGSize(width: width, height: height)
    }
}
