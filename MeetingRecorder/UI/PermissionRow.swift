import SwiftUI

// One thing macOS has to allow, with what it's for. The welcome window and
// Settings show the same rows.
struct PermissionRow: View {
    let title: String
    let purpose: String
    var symbol: String?
    let access: AccessState
    let ask: () -> Void
    let openSystemSettings: () -> Void

    var body: some View {
        SetupRow(title: title, detail: purpose, symbol: symbol) {
            switch access {
            case .allowed: DoneLabel("Allowed")
            case .notAsked: Button("Allow…", action: ask)
            // Asked and refused: macOS won't ask a second time.
            case .denied: Button("Open System Settings…", action: openSystemSettings)
            }
        }
    }
}

// A name with what it means under it, and a control at the end of the row.
struct SetupRow<Control: View>: View {
    let title: String
    let detail: String
    var symbol: String?
    @ViewBuilder let control: Control

    var body: some View {
        LabeledContent {
            control
        } label: {
            if let symbol {
                Label {
                    Text(title)
                    Text(detail)
                } icon: {
                    Image(systemName: symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                }
            } else {
                Text(title)
                Text(detail)
            }
        }
    }
}

struct DoneLabel: View {
    private let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Label(title, systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green)
    }
}
