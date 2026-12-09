import AppKit
import Combine
import SwiftUI

// The panel is a fixed, transparent canvas at the top of the screen; the
// black shape inside it morphs between states in SwiftUI with springs, the
// way Dynamic Island does. Animating the window frame instead could only
// follow one timing curve, could not be interrupted mid-flight, and swapped
// the content abruptly.
@MainActor
final class NotchPanelController {
    private let model: AppModel
    private let panel: NSPanel
    private let hostingView: NSHostingView<NotchView>
    private var pointerMonitors: [Any] = []
    private let hover = NotchHoverState()
    private var geometry = NotchGeometry.fallback
    private var cancellables: Set<AnyCancellable> = []
    private var hideWork: DispatchWorkItem?

    // Long enough for the shape to settle back into the housing before the
    // panel leaves the screen.
    private static let hideDelay: TimeInterval = 0.4

    init(model: AppModel) {
        self.model = model
        // Measure and place the canvas before the first render, so the shape
        // never starts from a zero-sized view and slides in from the corner.
        let screen = Self.preferredScreen
        let initialGeometry = screen.map(NotchGeometry.measure) ?? .fallback
        geometry = initialGeometry
        hostingView = NSHostingView(
            rootView: NotchView(model: model, geometry: initialGeometry, hover: hover)
        )
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configurePanel()
        if let screen { placeCanvas(on: screen) }
        observeModel()
        watchPointer()
    }

    func show() {
        applyCurrentVisibility()
    }

    private func configurePanel() {
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // The shape draws its own shadow, so it follows the morph.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
#if DEBUG
        panel.sharingType = .readOnly
#else
        panel.sharingType = .none
#endif
        hostingView.sizingOptions = []
        panel.contentView = hostingView
    }

    private func observeModel() {
        Publishers.CombineLatest3(
            model.$phase.removeDuplicates(),
            model.$notchCollapsed.removeDuplicates(),
            model.settings.$showsIdleNotchBar.removeDuplicates()
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _, _ in
                // Published values change in willSet; read them after.
                DispatchQueue.main.async { self?.applyCurrentVisibility() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyCurrentVisibility()
            }
            .store(in: &cancellables)
    }

    private func applyCurrentVisibility() {
        guard let screen = Self.preferredScreen else { return }
        updateGeometry(NotchGeometry.measure(screen))
        placeCanvas(on: screen)
        updatePointer()

        if NotchLayout.isOnScreen(
            phase: model.phase,
            showsIdleBar: model.settings.showsIdleNotchBar,
            hasHousing: NotchLayout.idleBarFits(geometry)
        ) {
            hideWork?.cancel()
            hideWork = nil
            if !panel.isVisible {
                // Show the shape at rest on the housing first, then let it
                // grow, so it emerges from the camera.
                var rest = Transaction()
                rest.disablesAnimations = true
                withTransaction(rest) { hover.holdsAtRest = true }
                panel.orderFrontRegardless()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 30) { [weak self] in
                    MainActor.assumeIsolated { self?.hover.holdsAtRest = false }
                }
            }
        } else if panel.isVisible, hideWork == nil {
            // Let the shape shrink back into the housing, then leave —
            // unless a queued meeting claims the notch in the meantime.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hideWork = nil
                    guard self.model.phase.isIdle,
                          !NotchLayout.isOnScreen(
                              phase: self.model.phase,
                              showsIdleBar: self.model.settings.showsIdleNotchBar,
                              hasHousing: NotchLayout.idleBarFits(self.geometry)
                          )
                    else { return }
                    self.panel.orderOut(nil)
                }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: work)
        }
    }

    private func placeCanvas(on screen: NSScreen) {
        let size = NotchLayout.canvasSize(geometry: geometry)
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        // Lay the hosting view out at the canvas size now, not lazily on
        // the first frame after the panel is shown.
        hostingView.frame = panel.contentLayoutRect
        hostingView.layoutSubtreeIfNeeded()
    }

    // The view lays its wings out around the same measured gap; it is
    // rebuilt only when the screen changes shape.
    private func updateGeometry(_ newGeometry: NotchGeometry) {
        guard newGeometry != geometry else { return }
        geometry = newGeometry
        hostingView.rootView = NotchView(model: model, geometry: newGeometry, hover: hover)
    }

    // The black shape, in screen coordinates, at its target size. Only it
    // takes the pointer: the transparent rest of the canvas lets clicks
    // through to the menu bar beneath.
    private var shapeFrame: NSRect {
        guard panel.isVisible, !model.phase.isIdle || model.settings.showsIdleNotchBar else { return .zero }
        let size = NotchLayout.size(for: model.phase, collapsed: model.notchCollapsed, geometry: geometry)
        return NSRect(
            x: panel.frame.midX - size.width / 2,
            y: panel.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    // A global monitor sees pointer moves while another app is active (it
    // needs no permission for mouse events); the local one covers the rare
    // moments this app is active.
    private func watchPointer() {
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePointer() }
        }) {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updatePointer() }
            return event
        }) {
            pointerMonitors.append(local)
        }
    }

    private func updatePointer() {
        // Idle has nothing to press; the bar only blends into the housing.
        let inside = !model.phase.isIdle && shapeFrame.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
        if hover.isHovering != inside {
            hover.isHovering = inside
        }
    }

    private static var preferredScreen: NSScreen? {
        NSScreen.builtIn
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}

// Whether the pointer rests on the panel. SwiftUI's onHover and tracking
// areas are unreliable in a non-activating panel of a background menu-bar
// app, so the controller watches pointer moves itself and publishes this.
@MainActor
final class NotchHoverState: ObservableObject {
    @Published var isHovering = false
    // Set while the panel is coming back on screen: the view shows the rest
    // state for a frame, then grows from it.
    @Published var holdsAtRest = false
}

// The shape of the top of the screen the overlay sits on, measured rather
// than assumed: notch widths differ between MacBook models (59 pt on an M5
// Pro MacBook Pro, about 185 pt on earlier ones), and a Mac mini, an iMac or
// an external display has no camera housing at all.
struct NotchGeometry: Equatable {
    // Width of the camera housing the wings must keep clear; 0 without one.
    var housingWidth: CGFloat
    // How far the housing reaches down; the idle surface matches it exactly.
    var housingHeight: CGFloat
    // Height of the band the overlay joins: the housing or the menu bar,
    // whichever reaches lower, so expanded states end flush with the menu bar.
    var height: CGFloat

    var hasHousing: Bool { housingWidth > 0 }

    // The OLED MacBook Pros replace the notch with a small floating camera
    // pill. There the tucked recording becomes a capsule that wraps the pill,
    // and the pure black surface switches its pixels off so the two merge.
    var isCameraPill: Bool { hasHousing && housingWidth < 120 }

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

    func centerGap(for phase: RecorderPhase) -> CGFloat {
        guard isCameraPill, phase.isCapturing else { return centerGap }
        return max(centerGap, Self.captureGap)
    }

    var widestCenterGap: CGFloat {
        isCameraPill ? max(centerGap, Self.captureGap) : centerGap
    }

    // The camera pill floats a little below the top edge. Shapes that rest
    // on it (idle, the tucked recording) inset their top so no black shows
    // above it.
    static let pillTopInset: CGFloat = 8

    static let fallback = NotchGeometry(housingWidth: 0, housingHeight: 0, height: 32)

    @MainActor
    static func measure(_ screen: NSScreen) -> NotchGeometry {
        let menuBar = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        guard let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX
        else {
            return NotchGeometry(housingWidth: 0, housingHeight: 0, height: max(24, menuBar))
        }
        let housingHeight = max(left.height, screen.safeAreaInsets.top)
        return NotchGeometry(
            housingWidth: right.minX - left.maxX,
            housingHeight: housingHeight,
            height: max(housingHeight, menuBar)
        )
    }
}

struct NotchLayout {
    // The idle surface is there to disappear into a physical camera housing.
    // Without one it would be a dark bar across the menu bar, so it only
    // shows where there is a housing, and can be switched off even then.
    // A floating camera pill needs nothing to blend into it, so it counts
    // as having no housing to fill here.
    static func isOnScreen(phase: RecorderPhase, showsIdleBar: Bool, hasHousing: Bool = true) -> Bool {
        (showsIdleBar && hasHousing) || !phase.isIdle
    }

    static func idleBarFits(_ geometry: NotchGeometry) -> Bool {
        geometry.hasHousing && !geometry.isCameraPill
    }

    // Each state is the measured centre gap plus a wing on either side, so
    // content always hugs the housing on whichever Mac this runs on.
    static func wingWidth(for phase: RecorderPhase, collapsed: Bool) -> CGFloat {
        if collapsed, phase.isRecording { return 54 }
        if collapsed { return 22 }
        switch phase {
        case .idle: return 0
        case .prompt: return 200
        case .recording: return 150
        case .preparing, .saving, .transcribing, .analyzing: return 112
        case .completed: return 160
        case .failed: return 200
        }
    }

    static let widestWing: CGFloat = 200
    // Room around the shape for its shadow.
    static let shadowMargin: CGFloat = 16

    // The panel holds every state at once, so the shape can morph inside it.
    static func canvasSize(geometry: NotchGeometry) -> CGSize {
        CGSize(
            width: geometry.widestCenterGap + 2 * widestWing + 2 * shadowMargin,
            height: max(geometry.height + 6, geometry.housingHeight + 3, 38) + shadowMargin
        )
    }

    static func size(for phase: RecorderPhase, collapsed: Bool, geometry: NotchGeometry) -> CGSize {
        let wing = wingWidth(for: phase, collapsed: collapsed)
        let width = phase.isIdle && !collapsed
            ? (geometry.hasHousing ? geometry.housingWidth : geometry.centerGap)
            : geometry.centerGap(for: phase) + 2 * wing
        let height: CGFloat
        if phase.isIdle {
            height = geometry.hasHousing ? geometry.housingHeight : geometry.height
        } else if collapsed, phase.isRecording {
            // The tucked recording hugs the housing rather than the menu bar.
            // A few points deeper than the housing so the capsule's lower edge
            // clears the camera pill's.
            height = max(geometry.hasHousing ? geometry.housingHeight + 3 : geometry.height, 30)
        } else if collapsed {
            height = geometry.height + 6
        } else {
            height = max(geometry.height, 38)
        }
        return CGSize(width: width, height: height)
    }
}
