import AppKit
import CoreGraphics

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    // The MacBook's own panel, found by hardware flag rather than by name:
    // localizedName is translated ("Integriertes Display", "内蔵ディスプレイ").
    static var builtIn: NSScreen? {
        screens.first { screen in
            screen.displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false
        }
    }
}
