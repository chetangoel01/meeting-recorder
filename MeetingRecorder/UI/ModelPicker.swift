import AppKit
import SwiftUI

// A native menu of OpenRouter's models. Under each is what it costs for an
// hour of meeting, the unit of the estimate in Settings, so two models can be
// compared without knowing what a token is. A short list (speech-to-text) is
// one menu with provider sections; a long one (hundreds of text models) puts
// each provider in a submenu so the menu fits on screen. The current model is
// checked, a model that isn't listed stays selected, and "Other…" takes any
// model ID. SwiftUI menus drop item subtitles, so this is an NSPopUpButton.
struct ModelPicker: View {
    @Binding var selection: String
    let models: [CatalogModel]
    let placeholder: String
    // US dollars for an hour of meeting, when OpenRouter lists a price.
    let cost: (CatalogModel) -> Double?
    @State private var editingCustom = false
    @State private var customID = ""

    var body: some View {
        LabeledContent("Model") {
            ModelMenuButton(
                title: currentLabel,
                selection: selection,
                models: models,
                detail: { CostEstimate.menuLabel(cost($0)) },
                select: { selection = $0 },
                other: {
                    customID = selection
                    editingCustom = true
                }
            )
            .fixedSize()
        }
        .help(selection)
        .alert("Model ID", isPresented: $editingCustom) {
            TextField(placeholder, text: $customID)
            Button("Use Model") {
                let trimmed = customID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { selection = trimmed }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any OpenRouter model ID, like \(placeholder).")
        }
    }

    private var currentLabel: String {
        models.first(where: { $0.id == selection })?.shortName ?? (selection.isEmpty ? placeholder : selection)
    }
}

private struct ModelMenuButton: NSViewRepresentable {
    let title: String
    let selection: String
    let models: [CatalogModel]
    let detail: (CatalogModel) -> String
    let select: (String) -> Void
    let other: () -> Void

    private static let flatLimit = 60
    // Labs whose models people pick most; the rest go under More Providers.
    private static let leadingProviders: Set<String> = [
        "anthropic", "deepseek", "google", "meta-llama", "mistralai",
        "moonshotai", "openai", "qwen", "x-ai", "z-ai",
    ]

    @MainActor
    final class Coordinator: NSObject {
        var select: (String) -> Void = { _ in }
        var other: () -> Void = {}
        var builtFor: [String] = []

        @objc func pick(_ item: NSMenuItem) {
            if let id = item.representedObject as? String { select(id) }
        }

        @objc func pickOther(_ item: NSMenuItem) {
            other()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.setContentHuggingPriority(.required, for: .horizontal)
        // A pop-up is as wide as its longest item; keep the name beside the
        // chevron, like the other pop-ups in the form.
        button.alignment = .right
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        coordinator.select = select
        coordinator.other = other
        // Rebuilding hundreds of items on every SwiftUI update is wasteful;
        // only rebuild when the list or the selection changes.
        let signature = [title, selection] + models.map(\.id)
        guard signature != coordinator.builtFor else { return }
        coordinator.builtFor = signature
        // A short list is a pop-up that opens on the checked model; a long
        // one is a pull-down of provider submenus.
        button.pullsDown = models.count > Self.flatLimit
        button.menu = menu(coordinator)
        if !button.pullsDown,
           let index = button.menu?.items.firstIndex(where: { $0.representedObject as? String == selection }) {
            button.selectItem(at: index)
        }
    }

    private func menu(_ coordinator: Coordinator) -> NSMenu {
        let menu = NSMenu()
        if models.count > Self.flatLimit {
            // A pull-down button shows its first item as its title.
            menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }

        let groups = Dictionary(grouping: models, by: \.provider)
            .map { (slug: $0.key, name: $0.value.first?.providerName ?? $0.key, models: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if !models.contains(where: { $0.id == selection }) {
            let current = NSMenuItem(title: selection.isEmpty ? title : selection, action: nil, keyEquivalent: "")
            current.state = .on
            current.subtitle = "Not in OpenRouter’s list"
            current.representedObject = selection
            menu.addItem(current)
            menu.addItem(.separator())
        }

        if models.count <= Self.flatLimit {
            for group in groups {
                menu.addItem(.sectionHeader(title: group.name))
                group.models.forEach { menu.addItem(item($0, coordinator)) }
            }
        } else {
            if let current = models.first(where: { $0.id == selection }) {
                menu.addItem(item(current, coordinator))
                menu.addItem(.separator())
            }
            for group in groups where Self.leadingProviders.contains(group.slug) {
                menu.addItem(submenu(group.name, group.models, coordinator))
            }
            let more = NSMenuItem(title: "More Providers", action: nil, keyEquivalent: "")
            more.submenu = NSMenu()
            for group in groups where !Self.leadingProviders.contains(group.slug) {
                more.submenu?.addItem(submenu(group.name, group.models, coordinator))
            }
            menu.addItem(more)
        }

        menu.addItem(.separator())
        let other = NSMenuItem(title: "Other…", action: #selector(Coordinator.pickOther(_:)), keyEquivalent: "")
        other.target = coordinator
        menu.addItem(other)
        return menu
    }

    private func submenu(_ name: String, _ models: [CatalogModel], _ coordinator: Coordinator) -> NSMenuItem {
        let parent = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        models.forEach { menu.addItem(item($0, coordinator)) }
        parent.submenu = menu
        if models.contains(where: { $0.id == selection }) { parent.state = .mixed }
        return parent
    }

    private func item(_ model: CatalogModel, _ coordinator: Coordinator) -> NSMenuItem {
        let item = NSMenuItem(title: model.shortName, action: #selector(Coordinator.pick(_:)), keyEquivalent: "")
        item.target = coordinator
        item.representedObject = model.id
        item.subtitle = detail(model)
        item.state = model.id == selection ? .on : .off
        return item
    }
}
