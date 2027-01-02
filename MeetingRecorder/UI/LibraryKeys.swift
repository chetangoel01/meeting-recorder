import AppKit
import SwiftUI

// The keys of the library that no menu has: arrows, Space, Return, Esc and
// Delete. SwiftUI hands keys to whatever has the focus, and here that is often
// nothing, or a text that was only clicked to copy from. So the window is
// asked, unless someone is typing or the sidebar wants the key.
enum LibraryKey: Equatable {
    case up, down, left, right, space, enter, escape, delete

    init?(keyCode: UInt16) {
        switch keyCode {
        case 126: self = .up
        case 125: self = .down
        case 123: self = .left
        case 124: self = .right
        case 49: self = .space
        case 36, 76: self = .enter
        case 53: self = .escape
        case 51, 117: self = .delete
        default: return nil
        }
    }

    // A list moves its own selection, and with keyboard navigation switched on
    // in System Settings, Space and Return press the button that has the focus.
    func isForLibrary(isTyping: Bool, isInList: Bool, usesKeyboardNavigation: Bool) -> Bool {
        if isTyping { return false }
        switch self {
        case .up, .down: return !isInList
        case .space, .enter: return !usesKeyboardNavigation
        case .left, .right, .escape, .delete: return true
        }
    }
}

struct LibraryKeys: NSViewRepresentable {
    // An open meeting gets the keys: the sidebar or the search field that led to
    // it would hold on to them.
    let isReading: Bool
    // True when the key was of use.
    let action: @MainActor (LibraryKey) -> Bool

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.action = action
        view.isReading = isReading
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    @MainActor
    final class KeyView: NSView {
        var action: (@MainActor (LibraryKey) -> Bool)?
        var isReading = false {
            didSet { if isReading, !oldValue { letGo() } }
        }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let isHandled = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return isHandled ? nil : event
            }
            // Otherwise the cursor would be in the search field.
            letGo()
        }

        private func letGo() {
            DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(nil) }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let key = LibraryKey(keyCode: event.keyCode)
            else { return false }
            let responder = window.firstResponder
            guard key.isForLibrary(
                isTyping: (responder as? NSTextView)?.isEditable == true,
                isInList: responder is NSTableView,
                usesKeyboardNavigation: NSApp.isFullKeyboardAccessEnabled
            ) else { return false }
            return action?(key) ?? false
        }
    }
}
