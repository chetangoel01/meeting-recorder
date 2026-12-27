import SafariServices
import SwiftUI

// Something that needs a name.
enum Naming: Equatable {
    case meeting(TranscriptRecord)
    // The meeting moves there right away.
    case newFolder(for: TranscriptRecord?)
    case folder(String)

    var title: String {
        switch self {
        case .meeting: "Rename Meeting"
        case .newFolder: "New Folder"
        case .folder: "Rename Folder"
        }
    }

    var name: String {
        switch self {
        case let .meeting(record): record.title
        case .newFolder: ""
        case let .folder(name): name
        }
    }
}

private struct NamingDialog: ViewModifier {
    @Binding var naming: Naming?
    let perform: (Naming, String) -> Void
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(naming?.title ?? "", isPresented: $naming.isPresent, presenting: naming) { thing in
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) {}
                Button("Save") { perform(thing, text) }
            }
            .onChange(of: naming) { if let naming { text = naming.name } }
    }
}

private struct AlertDialog: ViewModifier {
    @Bindable var model: PhoneModel
    let isActive: Bool

    func body(content: Content) -> some View {
        content.alert(
            model.alert?.title ?? "",
            isPresented: isActive ? $model.alert.isPresent : .constant(false),
            presenting: model.alert
        ) { alert in
            if alert.opensSettings {
                Button("Open Settings", action: model.openSystemSettings)
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: { alert in
            Text(alert.message)
        }
    }
}

// OpenRouter's page, inside the app: it answers to a port the app listens on,
// and that only works while the app is in front.
private struct SignInSheet: ViewModifier {
    @Bindable var model: PhoneModel
    let isActive: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: isActive ? $model.signInPage.isPresent : .constant(false), onDismiss: {
            // Closed by hand. After an answer the sign-in has moved on.
            model.account.cancelSignIn()
        }) {
            if let page = model.signInPage {
                SafariView(page: page)
                    .ignoresSafeArea()
            }
        }
    }
}

private struct SafariView: UIViewControllerRepresentable {
    let page: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: page)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

extension View {
    func naming(_ naming: Binding<Naming?>, perform: @escaping (Naming, String) -> Void) -> some View {
        modifier(NamingDialog(naming: naming, perform: perform))
    }

    // A sheet covers the view below it, so only the one on top presents.
    func phoneAlert(of model: PhoneModel, isActive: Bool = true) -> some View {
        modifier(AlertDialog(model: model, isActive: isActive))
    }

    func signInPage(of model: PhoneModel, isActive: Bool = true) -> some View {
        modifier(SignInSheet(model: model, isActive: isActive))
    }
}

private extension Optional {
    // For a presentation that ends by clearing what it presents.
    var isPresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}
