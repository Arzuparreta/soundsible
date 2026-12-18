import SoundsibleDesign
import SwiftUI

/// First run: pair by QR or code, sign in with an account, redeem an
/// invitation, or connect with a device token. Laid out like the web's
/// `Login.tsx`: a centred brand, the form, one main button.
struct PairingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        PairingScreen(form: model.pairing, inbox: model.deepLinks)
    }
}

/// The screen over a `PairingModel`, so a snapshot can render it without the
/// app's stores.
struct PairingScreen: View {
    @Bindable var form: PairingModel
    var inbox: DeepLinkInbox?

    @State private var isScanning = false
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isCard: Bool { horizontalSizeClass == .regular }

    var body: some View {
        ScrollView {
            column
                .padding(isCard ? theme.density.space2xl : 0)
                .background {
                    if isCard {
                        RoundedRectangle(cornerRadius: DesignTokens.radiusLg)
                            .fill(theme.palette.bgRaised.swiftUIColor.opacity(0.84))
                            .overlay {
                                RoundedRectangle(cornerRadius: DesignTokens.radiusLg)
                                    .stroke(theme.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                            }
                    }
                }
                .frame(maxWidth: isCard ? 420 : 340)
                .padding(.horizontal, theme.density.gutter)
                .padding(.top, theme.density.space3xl)
                .padding(.bottom, theme.density.space2xl)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background {
            ZStack {
                theme.canvasColor
                if isCard {
                    RadialGradient(
                        colors: [theme.palette.accentFaint.swiftUIColor, .clear],
                        center: UnitPoint(x: 0.5, y: 0.1),
                        startRadius: 0,
                        endRadius: 420
                    )
                }
            }
            .ignoresSafeArea()
        }
        .disabled(form.isWorking)
        .sheet(isPresented: $isScanning) {
            QRScannerSheet { scanned in
                isScanning = false
                form.handleScanned(scanned)
            }
        }
        .onAppear { if let inbox { form.consumePending(from: inbox) } }
        .onChange(of: inbox?.pendingInvite) { _, _ in if let inbox { form.consumePending(from: inbox) } }
        .onChange(of: inbox?.pendingPairPayload) { _, _ in if let inbox { form.consumePending(from: inbox) } }
    }

    private var column: some View {
        VStack(spacing: theme.density.spaceXl) {
            brand
            PairingButton(
                title: StationMessages.native("auth.scanQR"),
                systemImage: "qrcode.viewfinder",
                style: .secondary
            ) {
                form.clearErrors()
                isScanning = true
            }
            ChipGroup(
                label: StationMessages.native("auth.pairCode"),
                options: PairingEntryMode.allCases.map { ChipOption(value: $0, label: $0.title) },
                selection: $form.entryMode
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            PairingModeFields(form: form)
            if let message = form.errorMessage {
                NoticeBanner(tone: .danger, message: message)
            }
            PairingButton(title: form.submitTitle, isLoading: form.isWorking) {
                Task { await form.submit() }
            }
            .disabled(!form.canSubmit)
        }
    }

    private var brand: some View {
        VStack(spacing: theme.density.spaceSm) {
            RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                .fill(theme.accentColor)
                .frame(width: 48, height: 48)
                .overlay {
                    IconView(.playFilled, size: theme.density.iconLg)
                        .foregroundStyle(theme.inkOnAccent.swiftUIColor)
                }
                .shadow(color: theme.palette.accentGlow.swiftUIColor, radius: isCard ? 11 : 0, y: isCard ? 10 : 0)
                .accessibilityHidden(true)
            Text("Soundsible")
                .font(theme.font(.h1))
                .foregroundStyle(theme.palette.inkPrimary.swiftUIColor)
            Text(form.entryMode.blurb)
                .font(theme.font(.label))
                .foregroundStyle(theme.palette.inkSecondary.swiftUIColor)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
