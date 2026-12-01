import SwiftUI

struct PrivacySecurityView: View {
    @SwiftUI.AppStorage(PrivacySettings.incognitoKey, store: ContentPreferences.defaults) private var incognito = false
    @SwiftUI.AppStorage(PrivacySettings.captureProtectionKey, store: ContentPreferences.defaults) private var captureProtection = false
    @SwiftUI.AppStorage(PrivacySettings.encryptedDNSKey, store: ContentPreferences.defaults) private var encryptedDNS = EncryptedDNS.automatic.rawValue

    @SwiftUI.AppStorage(NetworkBypass.key, store: ContentPreferences.defaults) private var bypass = true
    @State private var routesReset = false

    var body: some View {
        Form {
            Section {
                Toggle(L10n.text("Incognito Mode"), isOn: $incognito)
                    .accessibilityIdentifier("privacy.incognito")
            } footer: {
                Text(L10n.text("While on, works you open, searches and viewing time aren’t recorded, and nothing is learned for recommendations. Works you save still go to your library."))
            }
            Section {
                Toggle(L10n.text("Hide During Screen Recording"), isOn: $captureProtection)
                    .accessibilityIdentifier("privacy.captureProtection")
            } footer: {
                Text(L10n.text("Covers the app while the screen is being recorded or mirrored. The app switcher always shows the cover instead of your library."))
            }
            SiriLibraryPrivacySection()
            if #available(iOS 18.0, *) {
                Section {
                    Text(L10n.text("Touch and hold TEGNAL on the Home Screen, then choose Require Face ID. The app then asks for Face ID or your passcode each time it opens."))
                        .font(.subheadline).foregroundStyle(.secondary)
                } header: {
                    Text(L10n.text("App Lock"))
                }
            }
            Section {
                Toggle(L10n.text("Bypass Network Filtering"), isOn: $bypass)
                    .accessibilityIdentifier("privacy.networkBypass")
                Button(L10n.text("network.reset.title")) {
                    FilteredHosts.forgetAll()
                    SiteCooldown.shared.clearAll()
                    routesReset = true
                }
                .accessibilityIdentifier("privacy.resetRoutes")
            } header: {
                Text(L10n.text("Network"))
            } footer: {
                Text(L10n.text("Reaches websites the network blocks by name without a separate VPN or bypass app. The start of each connection is sent in pieces and addresses are looked up over encrypted DNS. Websites are still verified as usual.") + "\n\n" + L10n.text("network.reset.footer"))
            }
            Section {
                Picker(L10n.text("Encrypted DNS"), selection: $encryptedDNS) {
                    ForEach(EncryptedDNS.choices) { Text($0.title).tag($0.rawValue) }
                }.accessibilityIdentifier("privacy.encryptedDNS")
            } footer: {
                Text(L10n.text("Looks up website addresses over an encrypted connection, so the network can’t see or change them. Auto uses it only where Bypass Network Filtering needs it."))
            }
        }
        .alert(L10n.text("network.reset.done"), isPresented: $routesReset) { Button(L10n.text("OK")) {} }
        .navigationTitle(L10n.text("Privacy & Security"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: bypass) { _, _ in NetworkBypass.applyStored() }
        .onChange(of: encryptedDNS) { _, _ in EncryptedDNS.applyStored(changed: true) }
        .onChange(of: captureProtection) { _, _ in ScreenCaptureGuard.shared.update() }
    }
}

/// Shown while a website is pausing picture downloads because they came too fast: what is going on,
/// when it ends on its own, and a way to try again now (which also sends the website back to its
/// usual route, the fix that used to need Bypass Network Filtering turned off).
struct SiteCooldownNotice: View {
    @State private var refusing: [(site: String, until: Date)] = []

    var body: some View {
        Group {
            if let first = refusing.first {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(first.until.timeIntervalSince(context.date).rounded(.up)))
                    HStack(spacing: 12) {
                        Image(systemName: "hourglass").font(.body.weight(.semibold)).foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.text("network.cooldown.title", first.site)).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(L10n.text("network.cooldown.detail", seconds.formatted())).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        Button(L10n.text("network.cooldown.retry")) { SiteCooldown.shared.clear(first.site) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .accessibilityIdentifier("network.cooldown.retry")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: refusing.map(\.site))
        .onAppear { refusing = SiteCooldown.shared.refusing }
        .onReceive(NotificationCenter.default.publisher(for: SiteCooldown.changed).receive(on: RunLoop.main)) { _ in
            refusing = SiteCooldown.shared.refusing
        }
    }
}
