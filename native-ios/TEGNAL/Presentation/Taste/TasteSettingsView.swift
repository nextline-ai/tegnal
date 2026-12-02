import SwiftUI

/// What the taste tuner needs from the Smart tab it was opened from.
struct TasteTunerContext {
    let feed: TasteFeedState
    let refresh: () -> Void
}

struct TasteSettingsView: View {
    let mode: TasteMode
    var source: String = ""
    var tuner: TasteTunerContext? = nil
    @Environment(AppEnvironment.self) private var env
    @State private var confirmReset = false
    private enum DisableTarget { case analysis }
    @State private var pendingDisable: DisableTarget?
    private var resolvedSource: String { source.isEmpty ? (mode == .comics ? MangaUrls.source : (env.booru.selectedServer ?? env.booru.servers.first)?.canonicalAddress ?? "") : source }
    var body: some View {
        Form {
            if let tuner {
                NavigationLink { TasteTunerView(mode: mode, feed: tuner.feed, source: resolvedSource, refresh: tuner.refresh) } label: {
                    Label(L10n.text("Tune your taste"), systemImage: "dial.low")
                }.accessibilityIdentifier("taste.tuner")
            }
            Section {
                NavigationLink { TasteReportsView(mode: mode, period: .week) } label: { Label(L10n.text("Weekly statistics"), systemImage: "chart.bar.xaxis") }
                    .accessibilityIdentifier("taste.settings.weekly")
                NavigationLink { RecapHomeView(mode: mode) } label: { Label(L10n.text("Recap"), systemImage: "book.pages") }
                    .accessibilityIdentifier("taste.settings.monthly")
            }
            Section(L10n.text("Smart Recommendations")) {
                NavigationLink { RecommendationSettingsView(mode: mode, initialSource: resolvedSource) } label: { Label(L10n.text("Recommendation filters"), systemImage: "line.3.horizontal.decrease") }
            }
            Section(L10n.text("Taste Analysis")) {
                Toggle(isOn: Binding(get: { env.taste.control.enabled }, set: { enabled in if enabled { env.taste.change { $0.enabled = true } } else { pendingDisable = .analysis } })) {
                    SettingsHelpLabel("Taste Analysis", help: "Uses the works you view and save to find recommendations and build your statistics. Turn off to pause new analysis without deleting your library.")
                }.accessibilityIdentifier("taste.enabled")
                NavigationLink { TasteAnalysisExclusionsView(mode: mode, source: resolvedSource) } label: {
                    HStack { Text(L10n.text("Analysis excluded tags")); Spacer(); Text(String(env.taste.control.analysisExcluded(mode, source: resolvedSource).count)).foregroundStyle(.secondary) }
                }.accessibilityIdentifier("taste.settings.exclusions")
                NavigationLink {
                    List {
                        ForEach(env.taste.control.excluded.sorted(), id: \.self) { key in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(TastePresentation.name(key.components(separatedBy: "\n").last ?? key)).font(.headline)
                                Text(TastePresentation.host(key.components(separatedBy: "\n").first ?? "")).font(.caption).foregroundStyle(.secondary)
                                Button(L10n.text("Include in recommendations")) { env.taste.change { $0.excluded.remove(key) } }.font(.subheadline)
                            }.padding(.vertical, 4)
                        }
                    }.navigationTitle(L10n.text("Excluded taste tags"))
                } label: {
                    HStack { Text(L10n.text("Excluded taste tags")); Spacer(); Text(String(env.taste.control.excluded.count)).foregroundStyle(.secondary) }
                }.disabled(env.taste.control.excluded.isEmpty)
            }
            Section {
                Toggle(isOn: Binding(get: { env.taste.control.cloudEnabled }, set: { enabled in env.taste.change { $0.cloudEnabled = enabled } })) {
                    SettingsHelpLabel("Sync analysis with iCloud", help: "Shares your taste analysis with your other devices through iCloud. iCloud Sync must also be on; other devices update when they next sync.")
                }.accessibilityIdentifier("taste.cloud")
                Text(env.taste.cloud.status).font(.footnote).foregroundStyle(.secondary)
                if !env.sync.enabled { Text(L10n.text("iCloud sync is off. Changes cannot reach your other devices until it is enabled.")) }
                DisclosureGroup(L10n.text("Storage details")) {
                    LabeledContent(L10n.text("Analysis time zone"), value: env.taste.control.timeZone)
                    LabeledContent(L10n.text("Retention"), value: L10n.text("Until you delete it"))
                }
            }
            Section {
                HStack(spacing: 4) {
                    Button(L10n.text("Delete all analysis data"), role: .destructive) { confirmReset = true }
                        .accessibilityIdentifier("taste.reset")
                    SettingsInfoButton(title: "Delete all analysis data", message: "Deletes viewing activity, taste evidence and reports. Saved works stay in your library. Existing works will not be analyzed again automatically.")
                }
                if let error = env.taste.error { Text(error).foregroundStyle(.red) }
            }
        }.navigationTitle(L10n.text("Taste Analysis Settings"))
        .alert(L10n.text("Turn off taste analysis?"), isPresented: Binding(get: { pendingDisable != nil }, set: { if !$0 { pendingDisable = nil } }), presenting: pendingDisable) { target in
            Button(L10n.text("Keep Enabled"), role: .cancel) { pendingDisable = nil }
            Button(L10n.text("Turn Off"), role: .destructive) {
                env.taste.change { $0.enabled = false }
                pendingDisable = nil
            }
        } message: { target in
            Text(L10n.text("New taste evidence, recommendations and reports will pause. Existing analysis and saved works are kept. Your other devices apply this choice after syncing."))
        }
        .confirmationDialog(L10n.text("Delete all analysis data?"), isPresented: $confirmReset, titleVisibility: .visible) {
            Button(L10n.text("Delete all analysis data"), role: .destructive) { env.taste.reset(); Task { await env.taste.synchronize(env: env) } }
        }
    }
}

extension View {
    /// A selector's fill: the light tint it always had, over a mostly opaque layer of the page's own
    /// background, so it reads the same at the top of a list and stays legible floating over pictures
    /// in the search header. Plain fills, no blur, so scrolling under it costs nothing.
    func selectorBackground<S: Shape>(in shape: S) -> some View {
        background {
            ZStack {
                shape.fill(.background.opacity(0.75))
                shape.fill(.quaternary.opacity(0.5))
            }
        }
    }
}

struct BrowseFilterMenu<Content: View>: View {
    let title: String
    let icon: String
    var iconOnly = false
    @ViewBuilder var content: () -> Content
    var body: some View {
        Menu(content: content) {
            if iconOnly {
                Image(systemName: icon).font(.subheadline.weight(.medium)).frame(width: 40, height: 40)
                    .selectorBackground(in: Circle()).accessibilityLabel(title)
            } else {
                Label(title, systemImage: icon).font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12).frame(minHeight: 40)
                    .selectorBackground(in: Capsule())
            }
        }
    }
}
struct RecommendationFilters: View {
    let mode: TasteMode
    let source: String
    var onChange: () -> Void = {}
    /// Sits beside a section title, which already says what these controls are.
    var compact = false
    @Environment(AppEnvironment.self) private var env
    private var preferences: RecommendationPreferences { env.taste.control.preferences(source: source) }
    var body: some View {
        HStack {
            if mode == .comics {
                BrowseFilterMenu(title: L10n.text(preferences.language.capitalized), icon: "globe", iconOnly: compact) {
                    Picker(L10n.text("Language"), selection: Binding(get: { preferences.language }, set: { language in update { $0.language = language } })) {
                        ForEach(["all", "korean", "japanese", "english"], id: \.self) { Text(L10n.text($0.capitalized)).tag($0) }
                    }
                }
            } else if !compact {
                Label(L10n.text("Recommendation filters"), systemImage: "line.3.horizontal.decrease").font(.subheadline).foregroundStyle(.secondary)
            }
            if !compact { Spacer() }
            BrowseFilterMenu(title: preferences.sort.title(mode), icon: "arrow.up.arrow.down", iconOnly: compact) {
                Picker(L10n.text("Sort"), selection: Binding(get: { preferences.sort }, set: { sort in update { $0.sort = sort } })) {
                    ForEach(RecommendationSort.options(mode, engine: env.booru.servers.first { $0.canonicalAddress == source }?.engine)) { Text($0.title(mode)).tag($0) }
                }
            }.accessibilityIdentifier("taste.sort")
        }
    }
    private func update(_ edit: (inout RecommendationPreferences) -> Void) {
        var value = preferences; edit(&value)
        env.taste.change { $0.setPreferences(value, source: source) }; onChange()
    }
}
struct RecommendationSettingsView: View {
    let mode: TasteMode
    var initialSource: String
    @Environment(AppEnvironment.self) private var env
    @State private var selectedSource = ""
    @State private var input = ""
    private var source: String {
        if mode == .comics { return MangaUrls.source }
        let target = selectedSource.isEmpty ? initialSource : selectedSource
        return (env.booru.servers.first { $0.canonicalAddress == target } ?? env.booru.servers.first)?.canonicalAddress ?? ""
    }
    private var preferences: RecommendationPreferences { env.taste.control.preferences(source: source) }
    var body: some View {
        Form {
            if mode == .booru {
                Picker(L10n.text("Server"), selection: Binding(get: { source }, set: { selectedSource = $0 })) {
                    ForEach(env.booru.servers) { Text($0.displayName).tag($0.canonicalAddress) }
                }
            }
            Section { RecommendationFilters(mode: mode, source: source) }.disabled(source.isEmpty)
            Section {
                HStack {
                    TextField(L10n.text("Default included tag"), text: $input).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(add)
                    Button(action: add) { Image(systemName: "plus.circle.fill").frame(width: 44, height: 44) }.disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(preferences.includedTags, id: \.self) { Text($0) }
                    .onDelete { indices in
                        var value = preferences; value.includedTags.remove(atOffsets: indices)
                        env.taste.change { $0.setPreferences(value, source: source) }
                    }
            } header: { SettingsHelpLabel("Default included tags", help: "Applies these tags to recommendations from this website only. All tags must match. Refresh recommendations after changing the filters.") }
        }.disabled(source.isEmpty).navigationTitle(L10n.text("Recommendation filters"))
    }
    private func add() {
        let tag = TasteTagPolicy.normalize(input)
        guard !source.isEmpty, !tag.isEmpty, !tag.hasPrefix("-"), !preferences.includedTags.contains(tag) else { return }
        var value = preferences; value.includedTags.append(tag)
        env.taste.change { $0.setPreferences(value, source: source) }; input = ""
    }
}

extension View {
    func transientMessage(_ message: Binding<String?>) -> some View {
        overlay(alignment: .bottom) {
            if let text = message.wrappedValue {
                Text(text).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                    .padding().background(.regularMaterial, in: Capsule()).padding()
                    .accessibilityIdentifier("sort.feedback")
                    .task(id: text) {
                        do { try await Task.sleep(for: .seconds(4)); if message.wrappedValue == text { message.wrappedValue = nil } } catch { }
                    }
            }
        }
    }
}
