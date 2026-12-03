import SwiftUI

/// Translation settings → AI Translation: this week's pages, the tier that sets them, and the reader's own API key.
struct CloudTranslationSettingsView: View {
    @State private var translator = CloudTranslator.shared
    @State private var hasKey = CloudTranslationKey.isSet

    /// The settings row's value.
    @MainActor static func summary(_ translator: CloudTranslator) -> String {
        if CloudTranslationKey.isSet { return L10n.text("Own API Key") }
        guard let pages = translator.pages else { return "" }
        if pages.isUnlimited() { return L10n.text("Unlimited") }
        return L10n.text("%@ Pages Left", pages.weeklyLeft.formatted())
    }

    var body: some View {
        Form {
            Section {
                if hasKey {
                    LabeledContent(L10n.text("This Week"), value: L10n.text("Own API Key"))
                } else if let pages = translator.pages {
                    if pages.isUnlimited(), let until = pages.unlimitedUntil {
                        LabeledContent(L10n.text("This Week"), value: L10n.text("Unlimited"))
                        LabeledContent(L10n.text("Unlimited Until"), value: until.formatted(.dateTime.month().day().weekday().hour().minute()))
                    } else {
                        LabeledContent(L10n.text("This Week"), value: L10n.text("%1$@ of %2$@ Pages Left", pages.weeklyLeft.formatted(), pages.weekly.formatted()))
                        if let resets = pages.resetsAt {
                            LabeledContent(L10n.text("Refills"), value: resets.formatted(.dateTime.month().day().weekday().hour().minute()))
                        }
                    }
                    if let tier = translator.status?.tier, !tier.isEmpty { LabeledContent(L10n.text("Tier"), value: tier) }
                } else {
                    ProgressView()
                }
            } header: { Text(L10n.text("Pages")) } footer: {
                Text(L10n.text("cloudTranslation.pages.footer"))
            }
            Section {
                NavigationLink { CloudTranslationKeyView { hasKey = CloudTranslationKey.isSet } } label: {
                    LabeledContent(L10n.text("Your API Key"), value: L10n.text(hasKey ? "On" : "Off"))
                }.accessibilityIdentifier("cloudTranslation.key")
            } footer: { Text(L10n.text("cloudTranslation.key.footer")) }
            Section {
                Text(L10n.text("cloudTranslation.privacy")).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(L10n.text("AI Translation")).navigationBarTitleDisplayMode(.inline)
        .task { await translator.refresh() }
    }
}

/// The reader's own Anthropic API key, kept in this device's keychain.
struct CloudTranslationKeyView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var key = CloudTranslationKey.apiKey ?? ""
    @State private var workspace = CloudTranslationKey.workspace ?? ""
    let changed: () -> Void

    var body: some View {
        Form {
            Section {
                SecureField(L10n.text("API Key"), text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("cloudTranslation.key.field")
                TextField(L10n.text("Workspace ID (Optional)"), text: $workspace)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: { Text(L10n.text("cloudTranslation.key.help")) }
            Section {
                Button(L10n.text("Save")) {
                    CloudTranslationKey.apiKey = key
                    CloudTranslationKey.workspace = workspace
                    changed(); dismiss()
                }.disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if CloudTranslationKey.isSet {
                    Button(L10n.text("Remove Key"), role: .destructive) {
                        CloudTranslationKey.apiKey = nil
                        CloudTranslationKey.workspace = nil
                        changed(); dismiss()
                    }
                }
            }
        }
        .navigationTitle(L10n.text("Your API Key")).navigationBarTitleDisplayMode(.inline)
    }
}

/// Asked once before AI translation first runs: the page's text goes to the server and to Claude.
struct CloudTranslationConsent: View {
    @Environment(\.dismiss) private var dismiss
    @State private var accepted = false
    /// Called after the reader agrees, once the sheet is closed (so a sheet that follows can open).
    let agreed: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "text.bubble")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.tint)
                .padding(.top, 28)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(L10n.text("AI Translation Uses Claude"))
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                Text(L10n.text("cloudTranslation.consent.body"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                Button {
                    CloudTranslator.hasConsent = true
                    accepted = true
                    dismiss()
                } label: {
                    Text(L10n.text("Agree and Translate")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("cloudTranslation.consent.agree")
                Button(L10n.text("Not Now")) { dismiss() }
                    .accessibilityIdentifier("cloudTranslation.consent.later")
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onDisappear { if accepted { agreed() } }
    }
}
