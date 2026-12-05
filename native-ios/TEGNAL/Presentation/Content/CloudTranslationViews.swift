import SwiftUI

/// Translation settings → AI Translation: this week's pages, the tier that sets them, and the reader's own API key.
struct CloudTranslationSettingsView: View {
    @State private var translator = CloudTranslator.shared
    @State private var hasKey = CloudTranslationKey.isSet

    /// The settings row's value.
    @MainActor static func summary(_ translator: CloudTranslator) -> String {
        if CloudTranslationKey.isSet { return L10n.text("Own API Key") }
        guard translator.usesServer else { return L10n.text("Off") }
        guard let pages = translator.pages else { return "" }
        if pages.isUnlimited() { return L10n.text("Unlimited") }
        return L10n.text("%@ Pages Left", pages.weeklyLeft.formatted())
    }

    var body: some View {
        Form {
            Section {
                if hasKey {
                    LabeledContent(L10n.text("This Week"), value: L10n.text("Own API Key"))
                } else if !translator.usesServer {
                    // Claude AI Translation is off: there are no pages to count, and the server isn't asked.
                    Text(L10n.text("cloudTranslation.switchedOff")).foregroundStyle(.secondary)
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
                    LabeledContent(L10n.text("Your API Key"), value: hasKey ? CloudTranslationKey.provider.title : L10n.text("Off"))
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

/// The reader's own API key, kept in this device's keychain: the service (Claude, DeepL, ChatGPT, Gemini, Hugging Face),
/// its key and the model, chosen from the list the service gives for the key each time this opens.
struct CloudTranslationKeyView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var provider = CloudTranslationKey.provider
    @State private var key = CloudTranslationKey.apiKey ?? ""
    @State private var workspace = CloudTranslationKey.workspace ?? ""
    @State private var model = CloudTranslationKey.model(for: CloudTranslationKey.provider) ?? ""
    @State private var models: [CloudTranslationModel] = []
    @State private var loading = false
    @State private var listError: String?
    let changed: () -> Void

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                Picker(L10n.text("Service"), selection: $provider) {
                    ForEach(CloudTranslationProvider.allCases) { Text($0.title).tag($0) }
                }
                .accessibilityIdentifier("cloudTranslation.key.provider")
                SecureField(L10n.text("API Key"), text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("cloudTranslation.key.field")
                if provider == .anthropic {
                    TextField(L10n.text("Workspace ID (Optional)"), text: $workspace)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } footer: { Text(L10n.text(provider.helpKey)) }
            if provider != .deepl {
                Section {
                    if models.isEmpty {
                        // No list (no key yet, or the service didn't answer): the model can still be typed.
                        TextField(provider.defaultModel ?? L10n.text("Default"), text: $model)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    } else {
                        Picker(L10n.text("Model"), selection: $model) {
                            Text(L10n.text("Default")).tag("")
                            ForEach(models) { Text($0.name == $0.id ? $0.id : "\($0.name) · \($0.id)").tag($0.id) }
                            if !model.isEmpty, !models.contains(where: { $0.id == model }) { Text(model).tag(model) }
                        }
                        .pickerStyle(.navigationLink)
                        .accessibilityIdentifier("cloudTranslation.key.model")
                    }
                    if loading {
                        HStack { ProgressView(); Text(L10n.text("Loading the latest models…")).foregroundStyle(.secondary) }
                    } else if let listError {
                        Text(L10n.text("The model list couldn’t be loaded: %@", listError)).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text(L10n.text("Model")) } footer: {
                    Text(L10n.text(provider == .anthropic ? "cloudTranslation.model.footer.anthropic" : "cloudTranslation.model.footer"))
                }
            }
            Section {
                Button(L10n.text("Save")) {
                    CloudTranslationKey.provider = provider
                    CloudTranslationKey.setAPIKey(key, for: provider)
                    CloudTranslationKey.setModel(model, for: provider)
                    if provider == .anthropic { CloudTranslationKey.workspace = workspace }
                    changed(); dismiss()
                }.disabled(trimmedKey.isEmpty)
                if CloudTranslationKey.apiKey(for: provider) != nil {
                    Button(L10n.text("Remove Key"), role: .destructive) {
                        CloudTranslationKey.setAPIKey(nil, for: provider)
                        CloudTranslationKey.setModel(nil, for: provider)
                        if provider == .anthropic { CloudTranslationKey.workspace = nil }
                        changed(); dismiss()
                    }
                }
            }
        }
        .navigationTitle(L10n.text("Your API Key")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: provider) { _, next in
            key = CloudTranslationKey.apiKey(for: next) ?? ""
            model = CloudTranslationKey.model(for: next) ?? ""
            models = []
        }
        // The list is read again whenever the service or the key changes (a short wait while the key is typed).
        .task(id: "\(provider.rawValue)|\(trimmedKey)|\(workspace)") { await loadModels() }
    }

    private func loadModels() async {
        listError = nil
        guard provider != .deepl, !trimmedKey.isEmpty else { models = []; return }
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        loading = true
        defer { loading = false }
        do {
            let own = CloudTranslationOwnKey(provider: provider, key: trimmedKey, workspace: workspace, model: nil)
            models = try await CloudTranslator.shared.models(for: own)
        } catch is CancellationError {
        } catch {
            models = []
            if case CloudTranslationError.ownKey(let detail) = error { listError = detail } else {
                listError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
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
