import AppKit
import SwiftUI

// The menu bar icon. MenuBarIconState decides what it shows; this draws it.
//
// The label lives for the whole session, so it is also the one view that can
// always open a window, including at launch, before any other view exists.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var handledSettingsRequest = 0
    @State private var handledLibraryRequest = 0

    init(model: AppModel) {
        self.model = model
        settings = model.settings
    }

    var body: some View {
        MenuBarPicture(state: state)
            .task(id: model.settingsOpenRequest) {
                guard model.settingsOpenRequest > handledSettingsRequest else { return }
                handledSettingsRequest = model.settingsOpenRequest
                try? await Task.sleep(for: .milliseconds(400))
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .task(id: model.libraryOpenRequest) {
                guard model.libraryOpenRequest > handledLibraryRequest else { return }
                handledLibraryRequest = model.libraryOpenRequest
                openWindow(id: "transcripts")
                NSApp.activate(ignoringOtherApps: true)
            }
            .task {
#if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                if let flagIndex = arguments.firstIndex(of: "--import"),
                   arguments.indices.contains(flagIndex + 1) {
                    AppModel.shared.importMeeting(from: URL(filePath: arguments[flagIndex + 1]))
                }
                if arguments.contains("--demo-library") {
                    openWindow(id: "transcripts")
                    NSApp.activate(ignoringOtherApps: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        NSApp.windows
                            .first { $0.identifier?.rawValue.contains("transcripts") == true }?
                            .setFrame(NSRect(x: 236, y: 160, width: 1040, height: 640), display: true)
                    }
                }
#endif
            }
    }

    private var state: MenuBarIconState {
        MenuBarIconState.make(
            phase: model.phase,
            microphone: model.microphone,
            callEnded: model.callHasEnded,
            otherCall: model.otherCall != nil,
            running: model.processingQueue.running?.state,
            needsAttention: model.needsAttention,
            showsTime: !model.showsControlsOnScreen
        )
    }
}

private struct MenuBarPicture: View {
    let state: MenuBarIconState
    @State private var now = Date.now

    var body: some View {
        switch state.picture {
        case let .symbol(name, value):
            Image(systemName: name, variableValue: value)
                .accessibilityLabel(state.label)
        case let .drawn(parts):
            Image(nsImage: Self.drawn(parts, now: now))
                .accessibilityLabel(state.label)
                .task(id: startOfClock(in: parts)) {
                    guard let start = startOfClock(in: parts) else { return }
                    while !Task.isCancelled {
                        now = .now
                        // On the second, so the time never skips one.
                        let elapsed = now.timeIntervalSince(start)
                        try? await Task.sleep(for: .seconds(1 - elapsed.truncatingRemainder(dividingBy: 1)))
                    }
                }
        }
    }

    private func startOfClock(in parts: [MenuBarIconState.Part]) -> Date? {
        parts.lazy.compactMap { part in
            if case let .time(start) = part { start } else { nil }
        }.first
    }

    // A MenuBarExtra label only renders a single image or text reliably; an
    // HStack or an open-ended timer Text collapses the item to nothing. So a
    // symbol with its time or its marks is drawn into one image, in the menu
    // bar's own colours.
    private static func drawn(_ parts: [MenuBarIconState.Part], now: Date) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let gap: CGFloat = 5
        let pictures = parts.map { part in
            switch part {
            case let .symbol(name, color):
                symbol(name, color: color)
            case let .time(start):
                text(ElapsedTime.text(now.timeIntervalSince(start)), font: font)
            }
        }
        let width = pictures.map(\.size.width).reduce(0, +) + gap * CGFloat(max(0, pictures.count - 1))
        let image = NSImage(size: NSSize(width: ceil(width), height: 18), flipped: false) { rect in
            var x: CGFloat = 0
            for picture in pictures {
                picture.draw(in: NSRect(
                    x: x,
                    y: (rect.height - picture.size.height) / 2,
                    width: picture.size.width,
                    height: picture.size.height
                ))
                x += picture.size.width + gap
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func symbol(_ name: String, color: MenuBarIconState.Part.Color) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        else { return NSImage() }
        // Coloured while drawing, so the label colour follows a light or dark
        // menu bar.
        return NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            switch color {
            case .red: NSColor.systemRed.set()
            case .yellow: NSColor.systemYellow.set()
            case .label: NSColor.labelColor.set()
            }
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    private static func text(_ string: String, font: NSFont) -> NSImage {
        let size = (string as NSString).size(withAttributes: [.font: font])
        return NSImage(size: NSSize(width: ceil(size.width), height: ceil(size.height)), flipped: false) { rect in
            (string as NSString).draw(
                in: rect,
                withAttributes: [.font: font, .foregroundColor: NSColor.labelColor]
            )
            return true
        }
    }
}
