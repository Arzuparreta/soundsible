import AVFoundation
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

/// First run & onboarding: pair by QR/code, sign in with credentials, redeem an invite,
/// or connect with a device token.
struct PairingView: View {
    enum EntryMode: String, CaseIterable, Identifiable {
        case code
        case signIn
        case invite
        case token

        var id: String { rawValue }

        var title: String {
            switch self {
            case .code: StationMessages.native("auth.pairCode")
            case .signIn: StationMessages.native("auth.signIn")
            case .invite: StationMessages.native("auth.invite")
            case .token: StationMessages.native("auth.manualToken")
            }
        }
    }

    @Environment(AppModel.self) private var model

    @State private var entryMode: EntryMode = .code
    @State private var isScanning = false
    @State private var serverAddress = ""
    @State private var code = ""
    @State private var username = ""
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var showPassword = false
    @State private var inviteInput = ""
    @State private var inviteValid: Bool?
    @State private var isCheckingInvite = false
    @State private var manualToken = ""
    @State private var isWorking = false
    @State private var localValidationError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        model.lastError = nil
                        localValidationError = nil
                        isScanning = true
                    } label: {
                        Label(StationMessages.native("auth.scanQR"), systemImage: "qrcode.viewfinder")
                            .font(.headline)
                    }
                } footer: {
                    Text(StationMessages.native("auth.pairFooter"))
                }

                Section {
                    Picker(StationMessages.native("auth.pairCode"), selection: $entryMode) {
                        ForEach(EntryMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: entryMode) { _, _ in
                        model.lastError = nil
                        localValidationError = nil
                    }

                    serverField

                    switch entryMode {
                    case .code:
                        codeSectionFields
                    case .signIn:
                        signInSectionFields
                    case .invite:
                        inviteSectionFields
                    case .token:
                        tokenSectionFields
                    }
                }

                if entryMode == .token {
                    Section {
                        Text(StationMessages.native("auth.manualFooter"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let error = localValidationError ?? model.lastError {
                    Section {
                        NoticeBanner(tone: .danger, message: error)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .navigationTitle("Soundsible")
            .disabled(isWorking)
            .overlay {
                if isWorking {
                    ProgressView().controlSize(.large)
                }
            }
            .sheet(isPresented: $isScanning) {
                QRScannerSheet { scanned in
                    isScanning = false
                    handleScannedPayload(scanned)
                }
            }
            .onAppear(perform: consumePendingOnboarding)
            .onChange(of: model.pendingInvite) { _, _ in
                consumePendingOnboarding()
            }
            .onChange(of: model.pendingPairPayload) { _, _ in
                consumePendingOnboarding()
            }
        }
    }

    private var serverField: some View {
        TextField("http://192.168.1.40:5005", text: $serverAddress)
            .textContentType(.URL)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    @ViewBuilder
    private var codeSectionFields: some View {
        TextField(StationMessages.shell("pairDevice.codeLabel"), text: $code)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
        Button(StationMessages.native("auth.pairCode")) {
            Task { await pairWithCode() }
        }
        .disabled(!canPairCode || isWorking)
    }

    @ViewBuilder
    private var signInSectionFields: some View {
        TextField(StationMessages.shell("login.username"), text: $username)
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        passwordInput(
            placeholder: StationMessages.shell("login.password"),
            text: $password,
            contentType: .password
        )
        Button(isWorking ? StationMessages.shell("login.signingIn") : StationMessages.shell("login.signIn")) {
            Task { await signIn() }
        }
        .disabled(!canSignIn || isWorking)
    }

    @ViewBuilder
    private var inviteSectionFields: some View {
        TextField(StationMessages.native("auth.inviteToken"), text: $inviteInput)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: inviteInput) { _, newValue in
                if let parsed = InviteLinkParser.parse(newValue),
                   let base = parsed.baseURL,
                   serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    serverAddress = base.absoluteString
                }
                inviteValid = nil
            }

        HStack {
            Button(StationMessages.native("auth.inviteVerify")) {
                Task { await verifyInvite() }
            }
            .disabled(normalizedURL == nil || resolvedInviteToken.isEmpty || isCheckingInvite || isWorking)
            Spacer()
            if isCheckingInvite {
                ProgressView()
            } else if inviteValid == true {
                StatusTag(StationMessages.native("auth.inviteValid"), tone: .success, systemImage: "checkmark.circle")
            } else if inviteValid == false {
                StatusTag(StationMessages.shell("invite.invalidTitle"), tone: .danger, systemImage: "xmark.circle")
            }
        }

        if inviteValid != false {
            TextField(StationMessages.shell("invite.username"), text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            passwordInput(
                placeholder: StationMessages.shell("invite.password"),
                text: $password,
                contentType: .newPassword
            )
            passwordInput(
                placeholder: StationMessages.shell("password.repeat"),
                text: $repeatPassword,
                contentType: .newPassword
            )
            if !repeatPassword.isEmpty && password != repeatPassword {
                Text(StationMessages.shell("password.mismatch"))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Text(StationMessages.shell("invite.passwordHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(isWorking ? StationMessages.shell("invite.creating") : StationMessages.shell("invite.create")) {
                Task { await redeemInvite() }
            }
            .disabled(!canRedeemInvite || isWorking)
        }
    }

    @ViewBuilder
    private var tokenSectionFields: some View {
        SecureField(StationMessages.native("auth.manualHeader"), text: $manualToken)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        Button(StationMessages.native("auth.manualConnect")) {
            Task { await connectManually() }
        }
        .disabled(normalizedURL == nil || manualToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
    }

    @ViewBuilder
    private func passwordInput(
        placeholder: String,
        text: Binding<String>,
        contentType: UITextContentType
    ) -> some View {
        HStack {
            if showPassword {
                TextField(placeholder, text: text)
                    .textContentType(contentType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } else {
                SecureField(placeholder, text: text)
                    .textContentType(contentType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Button {
                showPassword.toggle()
            } label: {
                Image(systemName: showPassword ? "eye.slash" : "eye")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(StationMessages.shell(showPassword ? "password.hide" : "password.show"))
            }
            .buttonStyle(.borderless)
        }
    }

    private var canPairCode: Bool {
        normalizedURL != nil && !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSignIn: Bool {
        normalizedURL != nil
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    private var resolvedInviteToken: String {
        InviteLinkParser.parse(inviteInput)?.token
            ?? inviteInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canRedeemInvite: Bool {
        normalizedURL != nil
            && !resolvedInviteToken.isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && password == repeatPassword
    }

    private var normalizedURL: URL? {
        Self.normalizeServerURL(serverAddress)
    }

    static func normalizeServerURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://\(text)" }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }

    private func consumePendingOnboarding() {
        if let invite = model.pendingInvite {
            model.pendingInvite = nil
            entryMode = .invite
            inviteInput = invite.token
            if let base = invite.baseURL {
                serverAddress = base.absoluteString
            }
            if normalizedURL != nil {
                Task { await verifyInvite() }
            }
            return
        }
        if let payload = model.pendingPairPayload {
            model.pendingPairPayload = nil
            entryMode = .code
            code = payload.code
            if let base = payload.baseURL {
                serverAddress = base.absoluteString
            }
            if normalizedURL != nil {
                Task { await pairWithCode() }
            }
        }
    }

    private func handleScannedPayload(_ scanned: String) {
        if let payload = PairingPayload.parse(scanned) {
            entryMode = .code
            code = payload.code
            if let base = payload.baseURL {
                serverAddress = base.absoluteString
            }
            Task { await pairWithCode() }
            return
        }
        if let parsed = InviteLinkParser.parse(scanned) {
            entryMode = .invite
            inviteInput = parsed.token
            if let base = parsed.baseURL {
                serverAddress = base.absoluteString
            }
            Task { await verifyInvite() }
            return
        }
        model.lastError = StationMessages.native("auth.invalidQR")
    }

    private func pairWithCode() async {
        guard let url = normalizedURL else { return }
        localValidationError = nil
        isWorking = true
        defer { isWorking = false }
        _ = await model.pair(baseURL: url, code: code.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func signIn() async {
        guard let url = normalizedURL else { return }
        localValidationError = nil
        isWorking = true
        defer { isWorking = false }
        let ok = await model.login(
            baseURL: url,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        if !ok {
            Log.lifecycle.warning("Credential sign-in did not complete")
        }
    }

    private func verifyInvite() async {
        guard let url = normalizedURL else { return }
        let token = resolvedInviteToken
        guard !token.isEmpty else { return }
        localValidationError = nil
        isCheckingInvite = true
        defer { isCheckingInvite = false }
        do {
            let preview = try await model.client.previewInvite(baseURL: url, token: token)
            inviteValid = preview.valid
            if !preview.valid {
                localValidationError = StationMessages.shell("invite.invalidBlurb")
            }
        } catch {
            Log.network.error("Invite preview failed: \(error.localizedDescription, privacy: .public)")
            inviteValid = nil
            localValidationError = error.localizedDescription
        }
    }

    private func redeemInvite() async {
        guard let url = normalizedURL else { return }
        guard password == repeatPassword else {
            localValidationError = StationMessages.shell("password.mismatch")
            return
        }
        localValidationError = nil
        isWorking = true
        defer { isWorking = false }
        _ = await model.acceptInvite(
            baseURL: url,
            token: resolvedInviteToken,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
    }

    private func connectManually() async {
        guard let url = normalizedURL else { return }
        localValidationError = nil
        isWorking = true
        defer { isWorking = false }
        _ = await model.pairManually(baseURL: url, token: manualToken.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

enum InviteLinkParser {
    struct Parsed: Equatable {
        let baseURL: URL?
        let token: String
    }

    static func parse(_ raw: String) -> Parsed? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        var token: String?
        var baseURL: URL?
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            var root = URLComponents()
            root.scheme = components.scheme
            root.host = components.host
            root.port = components.port
            baseURL = root.url
        } else if let stationParam = components.queryItems?.first(where: { $0.name == "station" || $0.name == "url" })?.value {
            baseURL = PairingView.normalizeServerURL(stationParam)
        }

        if let queryToken = components.queryItems?.first(where: { $0.name == "invite" || $0.name == "token" })?.value,
           !queryToken.isEmpty {
            token = queryToken
        } else {
            let parts = url.pathComponents.filter { $0 != "/" }
            if let idx = parts.firstIndex(of: "invite"), idx + 1 < parts.count {
                token = parts[idx + 1]
            } else if url.scheme?.lowercased() == "soundsible", url.host?.lowercased() == "invite", let first = parts.first {
                token = first
            }
        }

        guard let token, !token.isEmpty else { return nil }
        return Parsed(baseURL: baseURL, token: token)
    }
}

private struct QRScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var authorization: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var hasCamera = AVCaptureDevice.default(for: .video) != nil

    let onScan: (String) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if !hasCamera {
                    ContentUnavailableView(
                        StationMessages.native("camera.unavailable"),
                        systemImage: "video.slash"
                    )
                } else {
                    switch authorization {
                    case .authorized:
                        QRScannerView(onScan: onScan)
                            .ignoresSafeArea(edges: .bottom)
                    case .notDetermined:
                        ProgressView(StationMessages.shell("common.loading"))
                            .task {
                                let granted = await AVCaptureDevice.requestAccess(for: .video)
                                authorization = granted ? .authorized : .denied
                            }
                    case .denied, .restricted:
                        ContentUnavailableView {
                            Label(StationMessages.native("camera.denied"), systemImage: "lock.fill")
                        } actions: {
                            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                Button(StationMessages.native("camera.openSettings")) {
                                    openURL(settingsURL)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    @unknown default:
                        ContentUnavailableView(
                            StationMessages.native("camera.unavailable"),
                            systemImage: "video.slash"
                        )
                    }
                }
            }
            .navigationTitle(StationMessages.native("auth.scanQR"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                }
            }
        }
    }
}

private nonisolated final class CaptureSessionBox: @unchecked Sendable {
    let session = AVCaptureSession()
}

/// Camera view that reports the first QR payload it sees.
struct QRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerController {
        let controller = ScannerController()
        controller.onScan = onScan
        return controller
    }

    func updateUIViewController(_ controller: ScannerController, context: Context) {}

    final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        private let sessionBox = CaptureSessionBox()
        private var session: AVCaptureSession { sessionBox.session }
        /// Serializes start and stop. `startRunning` blocks for long enough
        /// to trip the watchdog if called on the main thread.
        private let sessionQueue = DispatchQueue(label: "com.soundsible.player.capture")
        private var preview: AVCaptureVideoPreviewLayer?
        private var hasReported = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black

            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input)
            else { return }
            session.addInput(input)

            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            preview = layer

            let box = sessionBox
            sessionQueue.async {
                box.session.startRunning()
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            preview?.frame = view.bounds
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            let box = sessionBox
            sessionQueue.async {
                if box.session.isRunning {
                    box.session.stopRunning()
                }
            }
        }

        nonisolated func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue else { return }
            Task { @MainActor [weak self] in
                self?.reportScan(value)
            }
        }

        private func reportScan(_ value: String) {
            guard !hasReported else { return }
            hasReported = true
            onScan?(value)
        }
    }
}
