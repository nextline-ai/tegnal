import SwiftUI

/// Translation settings → AI Translation: the pages left, when more come back, pages given back for shared translations,
/// the tier that sets them, and the reader's own API key.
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
            // A tier code's limited-time pages: a card that says so, and when they end (2026-12-06 (d)).
            if !hasKey, translator.usesServer, let status = translator.status, let pages = status.pages,
               let rung = status.ranks.first(where: { $0.rank == status.rank && $0.kind != .base && $0.kind != .review }) {
                Section {
                    CloudTranslationBenefitCard(rung: rung, pages: pages, base: status.ranks.first { $0.kind == .base })
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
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
                    } else if let daily = pages.daily {
                        // Pages refill each day (00:00 KST) up to the most a device holds.
                        LabeledContent(L10n.text("cloudTranslation.left"), value: L10n.text("%1$@ of %2$@ Pages Left", pages.weeklyLeft.formatted(), pages.weekly.formatted()))
                        if pages.weeklyLeft >= pages.weekly {
                            LabeledContent(L10n.text("Refills"), value: L10n.text("cloudTranslation.full"))
                        } else if daily > 0, let resets = pages.resetsAt {
                            LabeledContent(L10n.text("Refills"), value: L10n.text("cloudTranslation.refill", daily.formatted(), resets.formatted(.dateTime.weekday().hour().minute())))
                        }
                        if let most = pages.sharedMax, most > 0 {
                            LabeledContent(L10n.text("cloudTranslation.sharedBack"), value: L10n.text("cloudTranslation.sharedBack.value", (pages.shared ?? 0).formatted(), most.formatted()))
                        }
                    } else {
                        LabeledContent(L10n.text("This Week"), value: L10n.text("%1$@ of %2$@ Pages Left", pages.weeklyLeft.formatted(), pages.weekly.formatted()))
                        if let resets = pages.resetsAt {
                            LabeledContent(L10n.text("Refills"), value: resets.formatted(.dateTime.month().day().weekday().hour().minute()))
                        }
                    }
                    if let tier = translator.status?.tier, !tier.isEmpty { LabeledContent(L10n.text("Tier"), value: tier) }
                    if let base = pages.base {
                        LabeledContent(L10n.text("cloudTranslation.base"), value: L10n.text("cloudTranslation.base.value", base.weekly.formatted(), base.daily.formatted()))
                    }
                    if let status = translator.status, status.attestMode != "off" {
                        LabeledContent(L10n.text("cloudTranslation.verified"), value: L10n.text(status.verified ? "cloudTranslation.verified.yes" : "cloudTranslation.verified.no"))
                    }
                } else {
                    ProgressView()
                }
            } header: { Text(L10n.text("Pages")) } footer: {
                Text(L10n.text("cloudTranslation.pages.footer"))
            }
            if !hasKey, translator.usesServer, let status = translator.status, status.ranks.count > 1 {
                Section {
                    NavigationLink { CloudTranslationRanksView(status: status) } label: {
                        Label(L10n.text("cloudTranslation.ranks"), systemImage: "sparkles")
                    }.accessibilityIdentifier("cloudTranslation.ranks")
                }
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

/// A tier's colours: testers violet to pink, contributors orange to pink, admins gold.
extension CloudTranslationRank {
    var colors: [Color] {
        switch kind {
        case .tester: [Color(red: 0.36, green: 0.27, blue: 0.95), Color(red: 0.69, green: 0.25, blue: 0.93), Color(red: 0.98, green: 0.36, blue: 0.62)]
        case .contributor: [Color(red: 0.98, green: 0.45, blue: 0.16), Color(red: 0.96, green: 0.27, blue: 0.42), Color(red: 0.83, green: 0.18, blue: 0.62)]
        case .admin: [Color(red: 0.93, green: 0.62, blue: 0.10), Color(red: 0.98, green: 0.43, blue: 0.20), Color(red: 0.86, green: 0.22, blue: 0.36)]
        case .base, .review, nil: [Color.gray, Color.gray.opacity(0.7)]
        }
    }

    /// The end shown to the reader: the last moment of the last day (an end of 00:00 shows the day before).
    var lastDay: Date? { until?.addingTimeInterval(-1) }
}

/// The limited-time benefit (2026-12-06 (d)): a bright card with the tier, its pages next to the base, and how long they
/// last; after the end, a quiet thank-you that says the pages are back to the base.
struct CloudTranslationBenefitCard: View {
    let rung: CloudTranslationRank
    let pages: CloudTranslationPages
    let base: CloudTranslationRank?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let until = rung.until, until <= Date() { ended } else { live }
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                Text(L10n.text("cloudTranslation.benefit.badge"))
            }
            .font(.caption.weight(.bold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.white.opacity(0.22), in: Capsule())
            HStack(spacing: 10) {
                Image(systemName: rung.symbol)
                    .font(.title2.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(.white.opacity(0.22), in: Circle())
                Text(L10n.text("cloudTranslation.benefit.title", rung.title))
                    .font(.title2.bold())
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("cloudTranslation.benefit.most", rung.weekly.formatted()))
                    .font(.system(.largeTitle, design: .rounded).weight(.heavy))
                    .minimumScaleFactor(0.6).lineLimit(1)
                HStack(spacing: 8) {
                    chip(L10n.text("cloudTranslation.benefit.daily", rung.daily.formatted()))
                    if let base, base.weekly > 0, rung.weekly > base.weekly {
                        chip(L10n.text("cloudTranslation.benefit.times", (Double(rung.weekly) / Double(base.weekly)).formatted(.number.precision(.fractionLength(0...1)))))
                    }
                }
                if rung.shared > 0 { chip(L10n.text("cloudTranslation.benefit.shared", rung.shared.formatted())) }
            }
            Label(endText, systemImage: "hourglass")
                .font(.subheadline.weight(.semibold))
            Text(L10n.text("cloudTranslation.benefit.footer", (base?.weekly ?? pages.base?.weekly ?? 0).formatted()))
                .font(.footnote)
                .opacity(0.9)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack(alignment: .topTrailing) {
                LinearGradient(colors: rung.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "sparkle")
                    .font(.system(size: 90, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.18))
                    .offset(x: 18, y: -14)
                Image(systemName: "sparkle")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.white.opacity(0.25))
                    .padding(.top, 86).padding(.trailing, 70)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: rung.colors.last?.opacity(0.35) ?? .clear, radius: 14, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cloudTranslation.benefit")
    }

    private var endText: String {
        guard let last = rung.lastDay else { return L10n.text("cloudTranslation.benefit.noEnd") }
        let day = last.formatted(.dateTime.year().month().day())
        let calendar = Calendar.current
        let left = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: last)).day ?? 0
        return left <= 0 ? L10n.text("cloudTranslation.benefit.lastDay", day) : L10n.text("cloudTranslation.benefit.until", day, left.formatted())
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(.white.opacity(0.2), in: Capsule())
    }

    private var ended: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: rung.symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(Color.secondary.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("cloudTranslation.benefit.ended")).font(.headline)
                Text(L10n.text("cloudTranslation.benefit.ended.body", rung.title))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cloudTranslation.benefit.ended")
    }
}

/// Every tier and its translation pages: the base everyone keeps, then the limited-time benefits of testers, contributors
/// and admins, with who holds each and the way to the Discord.
struct CloudTranslationRanksView: View {
    let status: CloudTranslationClient.Status
    @Environment(\.openURL) private var openURL
    static let discord = URL(string: "https://discord.gg/DFT9Hm66Gz")!

    var body: some View {
        Form {
            Section {
                ForEach(status.ranks) { rung in row(rung) }
            } footer: { Text(L10n.text("cloudTranslation.ranks.footer")) }
            Section {
                Button { openURL(Self.discord) } label: {
                    Label(L10n.text("cloudTranslation.ranks.discord"), systemImage: "bubble.left.and.bubble.right.fill")
                }
                .accessibilityIdentifier("cloudTranslation.ranks.discord")
            } footer: { Text(L10n.text("cloudTranslation.ranks.discord.footer")) }
        }
        .navigationTitle(L10n.text("cloudTranslation.ranks")).navigationBarTitleDisplayMode(.inline)
    }

    private func isMine(_ rung: CloudTranslationRank) -> Bool {
        rung.kind == .base ? status.rank == nil || status.rank == "review" : rung.rank == status.rank
    }

    private func row(_ rung: CloudTranslationRank) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: rung.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(LinearGradient(colors: rung.kind == .base ? [Color.accentColor, Color.accentColor] : rung.colors,
                                           startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rung.title).font(.headline)
                    if isMine(rung) {
                        Text(L10n.text("cloudTranslation.ranks.mine"))
                            .font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color.accentColor, in: Capsule())
                    }
                }
                Text(rung.who).font(.subheadline).foregroundStyle(.secondary)
                Text(L10n.text("cloudTranslation.rank.pages", rung.weekly.formatted(), rung.daily.formatted()))
                    .font(.subheadline.weight(.semibold))
                Text(period(rung))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(rung.kind == .base ? Color.secondary : Color.orange)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func period(_ rung: CloudTranslationRank) -> String {
        if rung.kind == .base { return L10n.text("cloudTranslation.ranks.ongoing") }
        guard let last = rung.lastDay else { return L10n.text("cloudTranslation.ranks.limitedNoEnd") }
        return L10n.text("cloudTranslation.ranks.limited", last.formatted(.dateTime.year().month().day()))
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
