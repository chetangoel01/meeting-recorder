import SwiftUI
import UIKit

// Every folder has a colour and a symbol, so its meetings are found without
// reading. Folders are named by people and by the notes, so the symbol comes
// from the words in the name, and the colour from the whole name.
struct FolderLook: Equatable {
    let symbol: String
    let color: Color

    static let unfiled = FolderLook(symbol: "waveform", color: Color(.secondaryLabel))

    init(symbol: String, color: Color) {
        self.symbol = symbol
        self.color = color
    }

    init(_ folder: String, among folders: [String]) {
        symbol = Self.symbol(for: folder)
        color = Self.palette[Self.colors(of: folders)[folder] ?? Self.number(of: folder)]
    }

    // MARK: - Colours

    private static let palette: [Color] = [
        (0x2F6FED, 0x86ADFF), (0x1F8A62, 0x6CCFA6), (0x8A4BD0, 0xC79BF5), (0xC43D72, 0xF58FB4),
        (0xB8600E, 0xF5AE66), (0x0B7F8C, 0x69CBD6), (0x5750CC, 0xA6A1FA), (0x80623A, 0xD0B088),
    ].map { light, dark in
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }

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

    // MARK: - Symbols

    private static let symbols: [(words: [String], symbol: String)] = [
        (["hiring", "interview", "recruit", "candidate"], "person.badge.plus"),
        (["research", "experiment", "science"], "flask"),
        (["customer", "client", "support", "user"], "bubble.left"),
        (["sales", "pricing", "growth"], "chart.line.uptrend.xyaxis"),
        (["finance", "financial", "budget", "money", "tax"], "banknote"),
        (["design", "brand"], "paintpalette"),
        (["engineering", "development", "code", "tech", "infrastructure"], "chevron.left.forwardslash.chevron.right"),
        (["product"], "shippingbox"),
        (["marketing", "content", "press"], "megaphone"),
        (["legal", "contract"], "doc.text"),
        (["personal", "private", "home", "family", "house"], "house"),
        (["health", "medical", "doctor"], "heart"),
        (["school", "class", "course", "lecture", "university", "study"], "graduationcap"),
        (["team", "standup", "staff"], "person.3"),
        (["plan", "strategy", "roadmap"], "map"),
        (["job", "career", "work"], "briefcase"),
    ]

    static func symbol(for folder: String) -> String {
        let name = folder.lowercased()
        if name.contains("1:1") || name.contains("one on one") || name.contains("1-on-1") || name.contains("one-on-one") {
            return "person.2"
        }
        let words = name.split { !$0.isLetter && !$0.isNumber }
        return symbols.first { entry in
            words.contains { word in entry.words.contains { word.hasPrefix($0) } }
        }?.symbol ?? "folder"
    }
}

private extension UIColor {
    convenience init(rgb: Int) {
        self.init(
            red: CGFloat(rgb >> 16 & 0xFF) / 255,
            green: CGFloat(rgb >> 8 & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

struct FolderTile: View {
    let look: FolderLook
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(systemName: look.symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(look.color)
            .frame(width: 42, height: 42)
            .background(look.color.opacity(colorScheme == .dark ? 0.2 : 0.12), in: .rect(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
    }
}
