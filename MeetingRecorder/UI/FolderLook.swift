import SwiftUI

// Every folder has a colour, in Days and above the notes of its meetings. It
// comes from the name.
struct FolderLook: Equatable {
    let color: Color

    static let unfiled = FolderLook(color: .secondary)

    init(color: Color) {
        self.color = color
    }

    init(_ folder: String, among folders: [String]) {
        color = Self.palette[Self.colors(of: folders)[folder] ?? Self.number(of: folder)]
    }

    private static let palette: [Color] = [
        (0x2F6FED, 0x86ADFF), (0x1F8A62, 0x6CCFA6), (0x8A4BD0, 0xC79BF5), (0xC43D72, 0xF58FB4),
        (0xB8600E, 0xF5AE66), (0x0B7F8C, 0x69CBD6), (0x5750CC, 0xA6A1FA), (0x80623A, 0xD0B088),
    ].map(Color.init(light:dark:))

    // Two folders share a colour only when there are more folders than colours.
    static func colors(of folders: [String]) -> [String: Int] {
        var colors: [String: Int] = [:]
        var taken: Set<Int> = []
        for folder in folders.sorted() {
            if taken.count == palette.count { taken = [] }
            var number = number(of: folder)
            while taken.contains(number) { number = (number + 1) % palette.count }
            taken.insert(number)
            colors[folder] = number
        }
        return colors
    }

    // Swift's own hash is another one after every launch.
    private static func number(of folder: String) -> Int {
        let hash = folder.lowercased().utf8.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1) }
        return Int(hash % UInt64(palette.count))
    }
}

extension Color {
    // Each as 0xRRGGBB.
    init(light: Int, dark: Int) {
#if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            NSColor(Color(rgb: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light))
        })
#else
        self.init(uiColor: UIColor { UIColor(Color(rgb: $0.userInterfaceStyle == .dark ? dark : light)) })
#endif
    }

    private init(rgb: Int) {
        self.init(
            .sRGB,
            red: Double(rgb >> 16 & 0xFF) / 255,
            green: Double(rgb >> 8 & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}
