import SwiftUI

// The OpenRouter account in Settings: whether the app is signed in, how to
// sign in when it isn't, and what else would keep the next meeting from being
// transcribed. AccountSummary has the words.
struct AccountSection: View {
    @ObservedObject var account: OpenRouterAccount
    let fix: (MeetingFailure.Fix) -> Void
    @State private var isSigningOut = false
    @State private var now = Date.now

    var body: some View {
        let summary = AccountSummary(account.status, now: now)

        Section("OpenRouter Account") {
            LabeledContent {
                HStack {
                    ForEach(summary.actions, id: \.title) { action in
                        if action == .signIn {
                            Button(action.title) { perform(action) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Button(action.title) { perform(action) }
                        }
                    }
                }
            } label: {
                label(summary.title, summary.detail, mark: summary.mark)
            }
            .alert("Sign out of OpenRouter?", isPresented: $isSigningOut) {
                Button("Sign Out", role: .destructive, action: account.signOut)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Meeting Recorder forgets the key. Recordings are kept, but can’t be transcribed until you sign in again.")
            }
            .task(id: account.status) {
                // The last check gets older while the window is open.
                while !Task.isCancelled {
                    now = .now
                    try? await Task.sleep(for: .seconds(30))
                }
            }

            if let notice = summary.notice {
                LabeledContent {
                    Button(notice.action.title) { perform(notice.action) }
                } label: {
                    label(notice.title, notice.detail, mark: .warning)
                }
            }
            if summary.offersKeyEntry {
                APIKeyButton(account: account)
            }
        }
    }

    @ViewBuilder
    private func label(_ title: String, _ detail: String, mark: AccountSummary.Mark?) -> some View {
        if let mark {
            Label {
                Text(title)
                Text(detail)
            } icon: {
                switch mark {
                case .working:
                    ProgressView()
                        .controlSize(.small)
                case .good:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .warning:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }
        } else {
            Text(title)
            Text(detail)
        }
    }

    private func perform(_ action: AccountSummary.Action) {
        switch action {
        case .signIn: account.signIn()
        case .cancel: account.cancelSignIn()
        case .signOut: isSigningOut = true
        case .checkAgain: account.checkSavedKey()
        case let .fix(fix): self.fix(fix)
        }
    }
}

// The other way to connect an account, for people who have a key already.
struct APIKeyButton: View {
    let account: OpenRouterAccount
    @State private var isEnteringKey = false

    var body: some View {
        Button("Use an API Key Instead…") { isEnteringKey = true }
            .buttonStyle(.link)
            .sheet(isPresented: $isEnteringKey) { APIKeySheet(account: account) }
    }
}

private struct APIKeySheet: View {
    let account: OpenRouterAccount
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false

    var body: some View {
        Form {
            Section {
                SecureField("API Key", text: $key, prompt: Text("sk-or-v1-…"))
                    .onSubmit(save)
                    .disabled(isChecking)
            } header: {
                Text("Use an API Key")
                Text("It’s checked at OpenRouter first, then kept in your keychain.")
            } footer: {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                } else {
                    Link("Create a Key at OpenRouter…", destination: AppLinks.keys)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isChecking ? "Checking…" : "Save", action: save)
                    .disabled(isChecking || isEmpty)
            }
        }
        .onChange(of: key) { problem = nil }
    }

    private var isEmpty: Bool {
        key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        guard !isChecking, !isEmpty else { return }
        isChecking = true
        Task {
            defer { isChecking = false }
            do {
                try await account.use(key)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
