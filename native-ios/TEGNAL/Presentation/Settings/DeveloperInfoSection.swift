import SwiftUI

/// The same developer identity and support destinations in both library modes, last on Settings'
/// top level, with the "누가 만들었나요?" page the courses show.
struct DeveloperInfoSection: View {
    private let website = URL(string: "https://nextline.work")!
    private let community = URL(string: "https://discord.gg/DFT9Hm66Gz")!
    @State private var showingCreator = false

    var body: some View {
        Section {
            HStack {
                Spacer(minLength: 0)
                DeveloperLogo().frame(width: 230, height: 64)
                    .accessibilityLabel("NextLine")
                    .accessibilityIdentifier("developer.logo")
                Spacer(minLength: 0)
            }.padding(.vertical, 8)
            MemberBadgeRow()
            Button { showingCreator = true } label: {
                Label {
                    Text(L10n.text("creator.button")).foregroundStyle(.primary)
                } icon: {
                    NextLineMark().fill(Creator.gradient).frame(width: 17, height: 14)
                        .frame(width: 29, height: 29)
                        .background(Creator.ground, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .accessibilityIdentifier("settings.creator")
            .appSheet(isPresented: $showingCreator) { CreatorView() }
            Link(destination: website) {
                HStack(spacing: 12) {
                    Label(L10n.text("Website"), systemImage: "globe")
                    Spacer(minLength: 8)
                    Text("nextline.work")
                    Image(systemName: "arrow.up.right").font(.caption)
                }
            }.accessibilityIdentifier("developer.website")
            Link(destination: URL(string: "mailto:contact@nextline.work")!) {
                HStack {
                    Label(L10n.text("Email"), systemImage: "envelope")
                    Spacer()
                    Text("contact@nextline.work").foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("developer.email")
            VStack(spacing: 10) {
                developerButton("Discord", destination: community, identifier: "developer.community")
                developerButton("GitHub", destination: URL(string: "https://github.com/nextline-ai/tegnal")!, identifier: "developer.github")
            }.padding(.vertical, 8)
        }
    }
    private func developerButton(_ service: String, destination: URL, identifier: String) -> some View {
        Link(destination: destination) {
            Group {
                if let image = BundledWebP.image(service + "_button_" + (L10n.language == "ko" ? "kr" : "en")) {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .frame(maxWidth: 400)
            .frame(maxWidth: .infinity)
        }.buttonStyle(.plain)
            .accessibilityLabel(service == "Discord" ? L10n.text("Community & Bug Reports") + " · Discord" : L10n.text("View on GitHub"))
            .accessibilityIdentifier(identifier)
    }
}

/// A compact native invitation, separate from the developer section's large buttons.
struct DiscordInvitationBanner: View {
    @Environment(AppEnvironment.self) private var env
    private let discordColor = Color(red: 88 / 255, green: 101 / 255, blue: 242 / 255)
    var body: some View {
        if env.discordInvitationVisible {
            HStack(spacing: 8) {
                Link(destination: URL(string: "https://discord.gg/DFT9Hm66Gz")!) {
                    HStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right.fill")
                            .font(.body).foregroundStyle(.white)
                            .frame(width: 24)
                        Text(L10n.text("Join us on Discord")).font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.white)
                    .accessibilityIdentifier("discord.invitation.join")
                Button { env.dismissDiscordInvitation() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 28, height: 44)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless).accessibilityLabel(L10n.text("Close"))
                    .accessibilityIdentifier("discord.invitation.close")
            }.accessibilityIdentifier("discord.invitation")
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
                .listRowBackground(discordColor)
                .onAppear { env.recordDiscordInvitationDisplay() }
        }
    }
}


private struct DeveloperLogo: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = BundledWebP.image(colorScheme == .dark ? "nextline-logo-dark" : "nextline-logo-light") {
            Image(uiImage: image).resizable().scaledToFit()
        }
    }
}

/// WebP artwork shipped as plain bundle resources (asset catalogs don't take WebP); iOS decodes it natively.
enum BundledWebP {
    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ name: String) -> UIImage? {
        if let hit = cache.object(forKey: name as NSString) { return hit }
        guard let url = Bundle.main.url(forResource: name, withExtension: "webp"),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}
