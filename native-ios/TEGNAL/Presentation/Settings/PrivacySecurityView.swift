import SwiftUI

struct PrivacySecurityView: View {
    @SwiftUI.AppStorage(PrivacySettings.incognitoKey, store: ContentPreferences.defaults) private var incognito = false
    @SwiftUI.AppStorage(PrivacySettings.captureProtectionKey, store: ContentPreferences.defaults) private var captureProtection = false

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
        }
        .navigationTitle(L10n.text("Privacy & Security"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: captureProtection) { _, _ in ScreenCaptureGuard.shared.update() }
    }
}

/// Network: the in-app block bypass, this update's headline, on a page of its own under Privacy &
/// Security, opened by the white rhino that charges through what the network blocks.
struct NetworkSettingsView: View {
    @SwiftUI.AppStorage(PrivacySettings.encryptedDNSKey, store: ContentPreferences.defaults) private var encryptedDNS = EncryptedDNS.automatic.rawValue
    @SwiftUI.AppStorage(NetworkBypass.key(.image), store: ContentPreferences.defaults) private var imageBypass = true
    @SwiftUI.AppStorage(NetworkBypass.key(.comics), store: ContentPreferences.defaults) private var comicsBypass = true
    @SwiftUI.AppStorage(NetworkBypass.key(.video), store: ContentPreferences.defaults) private var videoBypass = true
    @State private var routesReset = false

    private func binding(_ mode: NetworkBypass.Mode) -> Binding<Bool> {
        switch mode {
        case .image: return $imageBypass
        case .comics: return $comicsBypass
        case .video: return $videoBypass
        }
    }

    var body: some View {
        Form {
            Section {
                NetworkRhinoHero()
                    .listRowInsets(EdgeInsets())
                    .accessibilityHidden(true)
            }
            Section {
                ForEach(NetworkBypass.Mode.allCases, id: \.self) { mode in
                    Toggle(L10n.text(mode.titleKey), isOn: binding(mode))
                        .accessibilityIdentifier("privacy.networkBypass." + mode.rawValue)
                }
                Button(L10n.text("network.reset.title")) {
                    FilteredHosts.forgetAll()
                    SiteCooldown.shared.clearAll()
                    routesReset = true
                }
                .accessibilityIdentifier("privacy.resetRoutes")
            } header: {
                Text(L10n.text("Strong Network Security"))
            } footer: {
                Text(L10n.text("network.secure.footer") + "\n\n" + L10n.text("network.reset.footer"))
            }
            Section {
                Picker(L10n.text("Encrypted DNS"), selection: $encryptedDNS) {
                    ForEach(EncryptedDNS.choices) { Text($0.title).tag($0.rawValue) }
                }.accessibilityIdentifier("privacy.encryptedDNS")
            } footer: {
                Text(L10n.text("network.dns.footer"))
            }
        }
        .alert(L10n.text("network.reset.done"), isPresented: $routesReset) { Button(L10n.text("OK")) {} }
        .navigationTitle(L10n.text("Network"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: [imageBypass, comicsBypass, videoBypass]) { _, _ in NetworkBypass.applyStored() }
        .onChange(of: encryptedDNS) { _, _ in EncryptedDNS.applyStored(changed: true) }
        .accessibilityIdentifier("settings.page.network")
    }
}

/// The Network page's banner: an abstract rhino head in profile, white on purple, horn first, with
/// the pieces of a connection streaming past it.
struct NetworkRhinoHero: View {
    static let top = Color(red: 0.604, green: 0.42, blue: 1)
    static let bottom = Color(red: 0.353, green: 0.165, blue: 0.84)
    var body: some View {
        ZStack {
            LinearGradient(colors: [Self.top, Self.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            NetworkRhinoArt(part: .trail).fill(.white.opacity(0.22))
            NetworkRhinoArt(part: .head).fill(.white, style: FillStyle(eoFill: true))
        }
        .frame(height: 200)
        .clipped()
    }
}

/// The art drawn in a 360 × 200 frame, centred and scaled to fit the height.
struct NetworkRhinoArt: Shape {
    enum Part { case head, trail }
    let part: Part

    func path(in rect: CGRect) -> Path {
        let scale = rect.height / 200
        let origin = CGPoint(x: rect.midX - 180 * scale, y: rect.minY)
        var path = Path()
        switch part {
        case .trail:
            for (x, y, width) in [(56.0, 62.0, 40.0), (34, 86, 56), (62, 110, 26), (40, 134, 36)] {
                path.addRoundedRect(in: CGRect(x: x, y: y, width: width, height: 6), cornerSize: CGSize(width: 3, height: 3))
            }
        case .head:
            path = Self.head.applying(CGAffineTransform(a: 1.45, b: 0, c: 0, d: 1.45, tx: 112, ty: 34))
        }
        return path.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x, ty: origin.y))
    }

    /// The head facing left, in a 120-point box: snout, the great curved horn, the small one, the
    /// brow, the ear and the neck running off the bottom; eye, nostril and inner ear cut out.
    static let head: Path = {
        var p = Path()
        func c(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            p.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }
        p.move(to: CGPoint(x: 10, y: 82))
        c(6, 74, 8, 64, 18, 58)
        c(10, 40, 14, 18, 28, 2)
        c(30, 22, 36, 40, 44, 52)
        c(48, 48, 51, 46, 55, 45)
        c(55, 38, 57, 32, 62, 26)
        c(65, 32, 67, 38, 67, 44)
        c(75, 42, 82, 40, 88, 36)
        c(88, 24, 93, 14, 102, 8)
        c(105, 18, 104, 28, 100, 38)
        c(112, 44, 120, 60, 120, 80)
        p.addLine(to: CGPoint(x: 120, y: 140))
        p.addLine(to: CGPoint(x: 64, y: 140))
        p.addLine(to: CGPoint(x: 64, y: 120))
        c(64, 108, 50, 96, 36, 96)
        c(24, 96, 14, 92, 10, 82)
        p.closeSubpath()
        p.addEllipse(in: CGRect(x: 67.5, y: 57.5, width: 9, height: 9))
        p.addEllipse(in: CGRect(x: 15.5, y: 71.5, width: 5, height: 5))
        p.move(to: CGPoint(x: 95, y: 32))
        c(95, 26, 97, 20, 100, 15)
        c(101, 22, 100, 28, 98, 34)
        p.closeSubpath()
        return p
    }()
}

/// Shown while a website is pausing picture downloads because they came too fast: what is going on,
/// when it ends on its own, and a way to try again now (which also sends the website back to its
/// usual route, the fix that used to need Strong Network Security turned off).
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
