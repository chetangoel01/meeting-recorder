import AppKit
import SwiftUI

// The menu bar menu. MenuContent decides what it says; this draws it with the
// system's own menu items.
struct MenuBarContent: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let sections = model.menuContent.sections
        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 { Divider() }
            if let header = section.header {
                Section(header) { items(section) }
            } else {
                items(section)
            }
        }
    }

    private func items(_ section: MenuSection) -> some View {
        ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
            MenuRow(item: item, perform: model.perform)
        }
    }
}

private struct MenuRow: View {
    let item: MenuItem
    let perform: (MenuCommand) -> Void

    var body: some View {
        control
            .badge(item.badge.map { Text($0) })
            .disabled(!item.isEnabled)
    }

    @ViewBuilder
    private var control: some View {
        switch item.command {
        case .record:
            // Through the intent, so macOS lets a Live Activity begin while
            // another app is in front.
            MeetingActivityButton(title: item.title, action: .record) { perform(.record) }
        case .start:
            MeetingActivityButton(title: item.title, action: .start) { perform(.start) }
        case .settings:
            Button(item.title) { perform(.settings) }
                .keyboardShortcut(",")
        case .quit:
            Button(item.title) { perform(.quit) }
                .keyboardShortcut("q")
        case let command?:
            if let isOn = item.isOn {
                Toggle(isOn: Binding(get: { isOn }, set: { _ in perform(command) })) { label }
            } else {
                Button { perform(command) } label: { label }
            }
        case nil:
            Button {} label: { label }
        }
    }

    // A menu item draws a second Text as its quieter second line.
    @ViewBuilder
    private var label: some View {
        Text(item.title)
        if let detail = item.detail { Text(detail) }
    }
}
