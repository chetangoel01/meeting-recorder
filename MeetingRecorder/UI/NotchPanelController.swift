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
        Publishers.CombineLatest4(
            model.liveMoments,
            model.$notchCollapsed.removeDuplicates(),
            // The system Live Activity takes over the moments it can show.
            model.$liveActivityOwnsControls.removeDuplicates(),
            model.settings.$showsNotchOverlay.removeDuplicates()
        )
            // Published values change in willSet; read them after.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyCurrentVisibility() }
            .store(in: &cancellables)

        model.liveMoments
            .map { $0?.announcement }
            .removeDuplicates()
            // By then it's settled whether the Live Activity shows it.
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] words in self?.announce(words) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyCurrentVisibility()
            }
            .store(in: &cancellables)
    }

    private func applyCurrentVisibility() {
        // Notifications and the menu bar item carry everything when the
        // overlay is off. While the system Live Activity shows a moment, the
        // overlay leaves the screen to it.
        guard model.settings.showsNotchOverlay, !model.liveActivityOwnsControls else {
            hideWork?.cancel()
            hideWork = nil
            panel.orderOut(nil)
            updatePointer()
            return
        }
        guard let screen = Self.preferredScreen else { return }
        updateGeometry(NotchGeometry.measure(screen))
        placeCanvas(on: screen)
        updatePointer()

        if !model.phase.isIdle {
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
            // Let the shape shrink back into the housing, then leave,
            // unless another meeting claims the overlay in the meantime.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hideWork = nil
                    guard self.model.phase.isIdle else { return }
                    self.panel.orderOut(nil)
                }
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: work)
        }
    }

    private func announce(_ words: String?) {
        guard panel.isVisible, let words else { return }
        var announcement = AttributedString(words)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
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
        guard panel.isVisible, let moment = model.liveMoment else { return .zero }
        let size = NotchLayout.size(
            for: moment,
            tucked: model.notchCollapsed,
            geometry: geometry,
            pastFirstHour: moment.isPastFirstHour()
        )
        let inset = NotchLayout.topInset(for: moment, geometry: geometry)
        return NSRect(
            x: panel.frame.midX - size.width / 2,
            y: panel.frame.maxY - size.height,
            width: size.width,
            height: size.height - inset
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
        let inside = shapeFrame.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == inside {
            panel.ignoresMouseEvents = !inside
        }
        if hover.isHovering != inside {
            hover.isHovering = inside
        }
    }

    // The screen with the camera, wherever the user happens to be working.
    static var preferredScreen: NSScreen? {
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

extension NotchGeometry {
    @MainActor
    static func measure(_ screen: NSScreen) -> NotchGeometry {
        let menuBar = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
#if DEBUG
        // `--notch-style pill|notch|none` previews another Mac's layout.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "--notch-style"), arguments.indices.contains(index + 1) {
            switch arguments[index + 1] {
            case "pill": return NotchGeometry(housingWidth: 59, housingHeight: 40, height: max(40, menuBar))
            case "notch": return NotchGeometry(housingWidth: 185, housingHeight: 32, height: max(32, menuBar))
            case "none": return NotchGeometry(housingWidth: 0, housingHeight: 0, height: max(24, menuBar))
            case "inline":
                return NotchGeometry(housingWidth: 0, housingHeight: 0, height: max(24, menuBar), inlineBar: true)
            default: break
            }
        }
#endif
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
