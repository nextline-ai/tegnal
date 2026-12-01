import SwiftUI
import UniformTypeIdentifiers

public struct OnboardingView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var tutorialMode: AppMode = .booru
    @State private var addingServer = false
    @State private var validating: BooruServer?
    /// A comics website's host whose bot check is open.
    @State private var verifyingHost: String?
    private var hasConnection: Bool { env.isSiteVerified || !env.booru.servers.isEmpty || !VideoStore.shared.sites.isEmpty }
    private let importsOnly: Bool
    public init(importsOnly: Bool = false) {
        self.importsOnly = importsOnly
        _step = State(initialValue: importsOnly ? 1 : 0)
    }
    private static let last = 2
    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !importsOnly {
                        HStack(spacing: 6) {
                            ForEach(0...Self.last, id: \.self) { index in
                                Capsule().fill(index <= step ? Color.accentColor : Color.secondary.opacity(0.18)).frame(height: 4)
                            }
                        }.padding(.top, 12)
                    }
                    if step == 0 { setup }
                    else if step == 1 { ImportHub() }
                    else { tutorial }
                }.padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    Button(action: next) {
                        Text(L10n.text(importsOnly ? "Done" : step == Self.last ? "Get Started" : (step == 0 && !hasConnection ? "Set Up Later" : "Continue"))).font(.headline)
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .tint(step == 0 && !hasConnection ? Color.secondary : Color.accentColor)
                        .accessibilityIdentifier("onboarding.continue")
                    if step == 0 {
                        NavigationLink { PrivacyPolicyView() } label: { Text(L10n.text("Privacy Policy")).font(.footnote) }
                            .accessibilityIdentifier("onboarding.privacy")
                    }
                }.padding(.horizontal, 24).padding(.vertical, 12).background(.bar)
            }
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if step > 0 && !importsOnly { Button { step -= 1 } label: { Image(systemName: "chevron.left") }.accessibilityLabel(L10n.text("Back")) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if env.isOnboardingCompleted { Button(L10n.text("Done")) { dismiss() } }
                }
            }
            .appSheet(item: $validating) { BooruValidationView(server: $0) }
            .appSheet(isPresented: Binding(get: { verifyingHost != nil }, set: { if !$0 { verifyingHost = nil } })) {
                if let verifyingHost { SiteVerificationView(host: verifyingHost) }
            }
            .appSheet(isPresented: $addingServer) { WebsiteConnectionEditor(server: nil) }
        }.environment(env.booru)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L10n.text("Connect a Website")).font(.largeTitle.bold())
            Text(L10n.text("Enter a comics or image website. We’ll detect its type and switch to the right mode.")).foregroundStyle(.secondary)
            WebsiteModeGuide()
            VStack(alignment: .leading, spacing: 16) {
                Button { addingServer = true } label: {
                    Label(L10n.text("Enter Website Address"), systemImage: "plus.circle")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("onboarding.addServer")
                // Every connected website by its whole address, as image websites always were.
                if env.isSiteVerified {
                    ForEach(Array(env.comicSites.enumerated()), id: \.element) { index, site in
                        HStack {
                            Label(site, systemImage: "checkmark.circle.fill").font(.subheadline)
                                .accessibilityIdentifier(index == 0 ? "onboarding.comicsConnected" : "onboarding.comics.\(site)")
                            Spacer()
                            Button { verifyingHost = SiteScope.$site.withValue(site) { MangaUrls.configuredHost } } label: {
                                Image(systemName: "checkmark.shield").frame(width: 36, height: 36)
                            }
                            .accessibilityLabel(L10n.text("Validate Client") + " " + site)
                        }
                    }
                }
                // A video website answers its own visitor check as it reads pages, so its shield only says it was recognized.
                ForEach(VideoStore.shared.sites) { site in
                    HStack {
                        Label(site.domain, systemImage: "checkmark.circle.fill").font(.subheadline)
                        Spacer()
                        Image(systemName: "checkmark.shield").foregroundStyle(.tint).frame(width: 36, height: 36).accessibilityHidden(true)
                    }
                    .accessibilityElement(children: .combine).accessibilityIdentifier("onboarding.videoConnected")
                }
                ForEach(env.booru.servers) { server in
                    HStack {
                        Label(server.displayName, systemImage: "checkmark.circle.fill").font(.subheadline)
                        Spacer()
                        Button { validating = server } label: { Image(systemName: "checkmark.shield").frame(width: 36, height: 36) }
                            .accessibilityLabel(L10n.text("Validate Client") + " " + server.displayName)
                    }
                }
            }.padding(18).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var tutorial: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L10n.text("Switch Modes")).font(.largeTitle.bold())
            Text(L10n.text("Use the top switch for comics and images."))
                .foregroundStyle(.secondary)
            VStack(spacing: 28) {
                HStack {
                    Text(L10n.text("Saved")).font(.headline)
                    Spacer()
                    AppModeSwitch(previewMode: $tutorialMode)
                    Spacer()
                    Image(systemName: "plus").frame(width: 32)
                }
                Image(systemName: tutorialMode.icon + ".fill")
                    .font(.system(size: 64)).foregroundStyle(.tint).contentTransition(.symbolEffect(.replace))
                Text(tutorialMode.title).font(.title2.bold())
            }.padding(24).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            Label(L10n.text("Each mode keeps its own library and settings."), systemImage: "square.stack.3d.up")
                .font(.footnote).foregroundStyle(.secondary)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("onboarding.tutorial")
    }

    private func next() {
        if importsOnly { dismiss(); return }
        if step < Self.last { step += 1 } else { env.isOnboardingCompleted = true; dismiss() }
    }
}

/// Settings' "Import Data" page, around the same ImportHub onboarding shows.
struct OnboardingImportsPage: View {
    var body: some View {
        ScrollView {
            ImportHub().padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(L10n.text("Import Data")).navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.page.importData")
    }
}
