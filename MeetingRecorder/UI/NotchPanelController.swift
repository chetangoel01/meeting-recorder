import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
final class NotchPanelController {
    private let model: AppModel
    private let panel: NSPanel
    private let hostingView: NSHostingView<NotchView>
    private var pointerMonitors: [Any] = []
    private let hover = NotchHoverState()
    private var geometry = NotchGeometry.fallback
    private var cancellables: Set<AnyCancellable> = []

    init(model: AppModel) {
        self.model = model
        hostingView = NSHostingView(
            rootView: NotchView(model: model, geometry: .fallback, hover: hover)
        )
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configurePanel()
        observeModel()
        watchPointer()
    }

    // A global monitor sees pointer moves while another app is active (it
    // needs no permission for mouse events); the local one covers the rare
    // moments this app is active.
    private func watchPointer() {
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }) {
            pointerMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }) {
            pointerMonitors.append(local)
        }
    }

    private func updateHover() {
        let inside = panel.isVisible && panel.frame.contains(NSEvent.mouseLocation)
        if hover.isHovering != inside {
            hover.isHovering = inside
        }
    }

    func show() {
        applyCurrentVisibility(animated: false)
    }

    private func configurePanel() {
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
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
        panel.contentView = hostingView
    }

    private func observeModel() {
        Publishers.CombineLatest3(
            model.$phase.removeDuplicates(),
            model.$notchCollapsed.removeDuplicates(),
            model.settings.$showsIdleNotchBar.removeDuplicates()
        )
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, collapsed, showsIdleBar in
                self?.applyVisibility(
                    phase: phase,
                    collapsed: collapsed,
                    showsIdleBar: showsIdleBar,
                    animated: true
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyCurrentVisibility(animated: false)
            }
            .store(in: &cancellables)
    }

    private func applyCurrentVisibility(animated: Bool) {
        applyVisibility(
            phase: model.phase,
            collapsed: model.notchCollapsed,
            showsIdleBar: model.settings.showsIdleNotchBar,
            animated: animated
        )
    }

    private func applyVisibility(
        phase: RecorderPhase,
        collapsed: Bool,
        showsIdleBar: Bool,
        animated: Bool
    ) {
        guard NotchLayout.isOnScreen(
            phase: phase,
            showsIdleBar: showsIdleBar,
            hasHousing: currentGeometry.hasHousing
        ) else {
            // Leave along the path it arrived on: shrink back to the notch
            // first, then order out — unless a queued meeting has claimed the
            // panel by the time the animation lands.
            updateFrame(for: .idle, collapsed: false, animated: animated) { [weak self] in
                guard let self, !self.shouldBeOnScreen else { return }
                self.panel.orderOut(nil)
            }
            return
        }

        // Returning from hidden, seed the notch-sized frame before showing so
        // the overlay grows out of it instead of appearing at full width.
        if !panel.isVisible {
            updateFrame(for: .idle, collapsed: false, animated: false)
            panel.orderFrontRegardless()
        }
        updateFrame(for: phase, collapsed: collapsed, animated: animated)
    }

    private var shouldBeOnScreen: Bool {
        NotchLayout.isOnScreen(
            phase: model.phase,
            showsIdleBar: model.settings.showsIdleNotchBar,
            hasHousing: currentGeometry.hasHousing
        )
    }

    private var currentGeometry: NotchGeometry {
        Self.preferredScreen.map(NotchGeometry.measure) ?? .fallback
    }

    // The view lays its wings out around the same measured gap the panel
    // was sized with; it is rebuilt only when the screen changes shape.
    private func updateGeometry(_ newGeometry: NotchGeometry) {
        guard newGeometry != geometry else { return }
        geometry = newGeometry
        hostingView.rootView = NotchView(model: model, geometry: newGeometry, hover: hover)
    }

    private func updateFrame(
        for phase: RecorderPhase,
        collapsed: Bool,
        animated: Bool,
        completion: (@MainActor () -> Void)? = nil
    ) {
        guard let screen = Self.preferredScreen else {
            completion?()
            return
        }
        let geometry = NotchGeometry.measure(screen)
        updateGeometry(geometry)
        let size = NotchLayout.size(for: phase, collapsed: collapsed, geometry: geometry)
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        // The tucked recording floats as a capsule; a window shadow would
        // outline it against a light menu bar.
        panel.hasShadow = phase != .idle && !(collapsed && phase.isRecording)

        let shouldAnimate = animated
            && panel.isVisible
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.32
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
                panel.animator().setFrame(frame, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.updateHover()
                    completion?()
                }
            }
        } else {
            panel.setFrame(frame, display: true)
            updateHover()
            completion?()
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
    static func isOnScreen(phase: RecorderPhase, showsIdleBar: Bool, hasHousing: Bool = true) -> Bool {
        (showsIdleBar && hasHousing) || !phase.isIdle
    }

    // Each state is the measured centre gap plus a wing on either side, so
    // content always hugs the housing on whichever Mac this runs on.
    static func wingWidth(for phase: RecorderPhase, collapsed: Bool) -> CGFloat {
        if collapsed, phase.isRecording { return 62 }
        if collapsed { return 22 }
        switch phase {
        case .idle: return 0
        case .prompt: return 190
        case .recording: return 150
        case .preparing, .saving, .transcribing, .analyzing: return 112
        case .completed: return 160
        case .failed: return 200
        }
    }

    static func size(for phase: RecorderPhase, collapsed: Bool, geometry: NotchGeometry) -> CGSize {
        let wing = wingWidth(for: phase, collapsed: collapsed)
        let width = phase.isIdle && !collapsed
            ? (geometry.hasHousing ? geometry.housingWidth : geometry.centerGap)
            : geometry.centerGap + 2 * wing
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
