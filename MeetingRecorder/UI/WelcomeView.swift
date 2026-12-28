import SwiftUI

// The first thing a new user sees: what the app needs, what each part is for,
// and a button that asks for it. macOS asks nothing before its button here is
// pressed.
struct WelcomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var account: OpenRouterAccount
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var opensAtLogin = true

    init(model: AppModel) {
        self.model = model
        account = model.account
    }

    var body: some View {
        VStack(spacing: 0) {
            introduction
                .padding(.top, 12)
                .padding(.horizontal, 72)
            Form {
                Section { required }
                Section("Optional") { optional }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Button("Start Using Meeting Recorder") {
                model.finishWelcome(opensAtLogin: opensAtLogin)
                dismissWindow(id: AppWindow.welcome.rawValue)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            // Someone who refused one of them has decided.
            .disabled(hasQuestionsLeft)
            .help(hasQuestionsLeft ? "Allow the microphone and system audio first" : "")
            .padding(.bottom, 24)
        }
        .frame(width: 520)
        .onAppear {
            model.openWindows.insert(.welcome)
            model.refreshAccess()
            account.refresh()
        }
        .onDisappear { model.openWindows.remove(.welcome) }
        // Back from System Settings, or from OpenRouter.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshAccess()
            account.refresh()
        }
    }

    private var hasQuestionsLeft: Bool {
        model.microphoneAccess == .notAsked || model.systemAudioAccess == .notAsked
    }

    private var introduction: some View {
        VStack(spacing: 6) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)
            Text("Welcome to Meeting Recorder")
                .font(.title.weight(.semibold))
            Text("Record a call from the menu bar and get a transcript and notes when it ends.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - What a meeting needs

    @ViewBuilder
    private var required: some View {
        PermissionRow(
            title: "Microphone",
            purpose: "Records your side of the call.",
            symbol: "microphone.fill",
            access: model.microphoneAccess,
            ask: { Task { await model.requestMicrophoneAccess() } },
            openSystemSettings: { model.openPrivacySettings(for: .microphone) }
        )
        PermissionRow(
            title: "System Audio",
            purpose: model.systemAudioAccess == .denied
                ? "Switch on Meeting Recorder under System Audio Recording Only."
                : "Records everyone else. It never sees your screen.",
            symbol: "speaker.wave.2.fill",
            access: model.systemAudioAccess,
            ask: model.requestSystemAudioAccess,
            openSystemSettings: model.requestSystemAudioAccess
        )
        SetupRow(title: "OpenRouter", detail: accountDetail, symbol: "waveform") {
            switch account.status {
            case .signingIn:
                Button("Cancel", action: account.cancelSignIn)
            case .checking:
                ProgressView()
                    .controlSize(.small)
            case .signedIn, .unchecked:
                DoneLabel("Signed In")
            case .signedOut, .rejected:
                Button("Sign In…", action: account.signIn)
            }
        }
        if !model.hasAPIKey, account.status != .signingIn {
            APIKeyButton(account: account)
        }
        // A new account is empty, and the first meeting would be the one to
        // find out.
        if let notice = AccountSummary(account.status).notice, case let .fix(fix) = notice.action {
            SetupRow(title: notice.title, detail: notice.detail, symbol: "creditcard.fill") {
                Button(fix.title) { model.fix(fix) }
            }
        }
    }

    private var accountDetail: String {
        switch account.status {
        case .signingIn:
            "Continue in your browser."
        case let .signedOut(failure?):
            "Couldn’t sign in: \(failure.reasonAfterBecause)."
        case .rejected:
            "\(MeetingFailure(.keyRejected).reason). Sign in to get a new one."
        case .signedOut(nil), .checking, .signedIn, .unchecked:
            "Transcribes the audio and writes the notes, billed to your account."
        }
    }

    // MARK: - What makes it nicer

    @ViewBuilder
    private var optional: some View {
        PermissionRow(
            title: "Calendar",
            purpose: "Names your meetings and lists who was there.",
            symbol: "calendar",
            access: model.calendarAccess,
            ask: { model.setUsesCalendar(true) },
            openSystemSettings: { model.openPrivacySettings(for: .calendars) }
        )
        PermissionRow(
            title: "Notifications",
            purpose: "Tells you when notes are ready.",
            symbol: "bell.fill",
            access: model.notificationAccess,
            ask: { Task { await model.requestNotificationAccess() } },
            openSystemSettings: model.openNotificationSettings
        )
        Toggle("Open at Login", isOn: $opensAtLogin)
    }
}
