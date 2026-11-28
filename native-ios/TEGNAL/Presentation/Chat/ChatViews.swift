import SwiftUI

// AI 챗봇 (beta): the settings row, the invite-code gate, the one-time notice and the bot list (`docs/features/chatbots.md` §5).

/// The row under Challenge Roulette in image-mode settings, with its beta badge.
struct ChatSettingsLabel: View {
    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(L10n.text("chat.title"))
                ChatBetaBadge()
            }
        } icon: { SettingsIconTile(symbol: "bubble.left.and.text.bubble.right.fill", tint: .indigo) }
        .accessibilityElement(children: .combine)
    }
}

/// On a tester (unsafe) bot, open only on devices that entered the invite code.
struct ChatTesterBadge: View {
    var body: some View {
        Text(L10n.text("chat.tester"))
            .font(.caption2.weight(.bold)).foregroundStyle(.orange)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.orange.opacity(0.14), in: Capsule())
    }
}

struct ChatBetaBadge: View {
    var body: some View {
        Text(L10n.text("chat.beta"))
            .font(.caption2.weight(.bold))
            .foregroundStyle(.indigo)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.indigo.opacity(0.14), in: Capsule())
    }
}

/// Where the row leads: the bot list, for everyone. The device registers itself without a code (§5).
struct ChatHomeView: View {
    let source: any BooruProviding
    @Environment(AppEnvironment.self) private var env
    var body: some View {
        ChatBotListView(chat: env.chat, source: source)
            .navigationTitle(L10n.text("chat.title"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Invite code

/// One field: the shared invite code that opens the tester chatbots on this device.
struct ChatCodeSheet: View {
    let chat: ChatStore
    @State private var code = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L10n.text("chat.code.field"), text: $code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.done).focused($focused)
                        .onSubmit(unlock)
                        .onChange(of: code) { _, _ in chat.clearUnlockError() }
                        .accessibilityIdentifier("chat.code")
                } header: {
                    Text(L10n.text("chat.code.body")).textCase(nil).font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 6)
                } footer: {
                    if let error = chat.unlockError {
                        Label(error.localizedDescription, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                            .accessibilityIdentifier("chat.codeError")
                    }
                }
            }
            .navigationTitle(L10n.text("chat.code.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if chat.unlocking { ProgressView() }
                    else {
                        Button(L10n.text("chat.code.open"), action: unlock)
                            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("chat.codeOpen")
                    }
                }
            }
            .onAppear { focused = true; chat.clearUnlockError() }
        }
        .presentationDetents([.medium, .large])
    }
    private func unlock() {
        Task { if await chat.unlock(code: code) { dismiss() } }
    }
}

// MARK: - Notice

/// Shown once, before the first message: what is sent where.
struct ChatNoticeView: View {
    let chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "hand.raised.fill").font(.largeTitle).foregroundStyle(.indigo).accessibilityHidden(true)
                Text(L10n.text("chat.notice.title")).font(.title2.bold())
                VStack(alignment: .leading, spacing: 12) {
                    point("paperplane", "chat.notice.sent")
                    point("iphone", "chat.notice.device")
                    point("exclamationmark.bubble", "chat.notice.mistakes")
                }
            }
            .frame(maxWidth: 560, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button { chat.acceptNotice(); dismiss() } label: {
                    Text(L10n.text("chat.notice.accept")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).tint(.indigo).accessibilityIdentifier("chat.noticeAccept")
                Button(L10n.text("chat.notice.later")) { dismiss() }.font(.subheadline).tint(.indigo)
            }.padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
        }
    }
    private func point(_ symbol: String, _ key: String) -> some View {
        Label { Text(L10n.text(key)).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(.indigo) }
            .font(.body)
    }
}

// MARK: - Bots

struct ChatBotListView: View {
    let chat: ChatStore
    let source: any BooruProviding
    @State private var lab = LabStore.shared
    @State private var shopItem: ShopItemID?
    @State private var enteringCode = false
    @State private var infoBot: ChatBot?
    @Environment(\.openURL) private var openURL
    var body: some View {
        Group {
            if let list = chat.list {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        banners(list)
                        // Two columns on a phone, more as the width grows (iPad, Mac).
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 158, maximum: 230), spacing: 12, alignment: .top)], spacing: 12) {
                            ForEach(list.bots) { bot in card(bot) }
                        }
                        if list.bots.isEmpty {
                            ContentUnavailableView(L10n.text("chat.list.empty"), systemImage: "bubble.left.and.bubble.right")
                        }
                        codeRow
                        if list.dailyLimit > 0, let remaining = chat.remaining {
                            Label(L10n.text("chat.list.remaining", String(remaining), String(list.dailyLimit)), systemImage: "bubble.left.and.text.bubble.right")
                                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 2)
                        }
                    }
                    .padding(16).frame(maxWidth: 1100).frame(maxWidth: .infinity)
                }
                .refreshable { await chat.refreshBots() }
            } else if let error = chat.listError {
                ContentUnavailableView {
                    Label(L10n.text("chat.list.failed"), systemImage: "wifi.exclamationmark")
                } description: { Text(error.localizedDescription) } actions: {
                    Button(L10n.text("Try Again")) { Task { await chat.refreshBots() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView(L10n.text("Loading"))
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .task { await chat.refreshBots() }
        .appSheet(item: $shopItem) { LabShopItemSheet(itemID: $0.id) }
        .appSheet(isPresented: $enteringCode) { ChatCodeSheet(chat: chat) }
        .appSheet(item: $infoBot) { ChatBotInfoView(bot: $0, chat: chat) }
    }

    /// Under the bots: the invite code for the tester chatbots, or that they are open on this device.
    @ViewBuilder private var codeRow: some View {
        if chat.unlocked {
            Label(L10n.text("chat.code.unlocked"), systemImage: "checkmark.seal.fill").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.top, 6)
                .accessibilityIdentifier("chat.unlocked")
        } else {
            Button { enteringCode = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "key.fill").font(.body.weight(.semibold)).foregroundStyle(.orange)
                        .frame(width: 34, height: 34).background(Color.orange.opacity(0.14), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("chat.code.title")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(L10n.text("chat.code.hint")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(12)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain).padding(.top, 6)
            .accessibilityIdentifier("chat.enterCode")
        }
    }

    @ViewBuilder private func banners(_ list: ChatBotList) -> some View {
        if list.access == .closed {
            banner("pause.circle.fill", L10n.text("chat.list.closed"), tint: .orange).accessibilityIdentifier("chat.closed")
        }
        if chat.offline {
            banner("wifi.slash", L10n.text("chat.list.offline"), tint: .secondary).accessibilityIdentifier("chat.offline")
        }
        if let notice = list.notice, !notice.isEmpty {
            banner("megaphone.fill", notice.text, tint: .indigo).accessibilityIdentifier("chat.notice")
        }
    }

    private func banner(_ symbol: String, _ text: String, tint: Color) -> some View {
        Label { Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Tapping a card opens the conversation (or the shop / the store for a locked or outdated bot); the ⓘ in its
    /// corner and the long-press menu open the bot's page.
    @ViewBuilder private func card(_ bot: ChatBot) -> some View {
        let availability = ChatBotAvailability.of(bot, build: AppNotice.build, owns: lab.owns)
        cardLink(bot, availability)
            .overlay(alignment: .topTrailing) {
                Button { infoBot = bot } label: {
                    Image(systemName: "info").font(.footnote.weight(.bold)).foregroundStyle(.white)
                        .frame(width: 28, height: 28).background(.black.opacity(0.35), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(2)
                .accessibilityLabel(L10n.text("chat.info.open", bot.name.text))
                .accessibilityIdentifier("chat.info.\(bot.id)")
            }
            .contextMenu {
                Button(L10n.text("chat.info.title"), systemImage: "info.circle") { infoBot = bot }
            }
    }

    @ViewBuilder private func cardLink(_ bot: ChatBot, _ availability: ChatBotAvailability) -> some View {
        switch availability {
        case .available:
            NavigationLink { ChatConversationView(chat: chat, botID: bot.id, source: source) } label: {
                ChatBotCard(bot: bot, availability: availability)
            }.buttonStyle(.plain).accessibilityIdentifier("chat.bot.\(bot.id)")
        case .locked(let product):
            Button { shopItem = ShopItemID(id: product) } label: { ChatBotCard(bot: bot, availability: availability) }
                .buttonStyle(.plain).accessibilityIdentifier("chat.bot.\(bot.id)")
        case .needsUpdate:
            Button { openURL(AppNotices.shared.storeURL) } label: { ChatBotCard(bot: bot, availability: availability) }
                .buttonStyle(.plain).accessibilityIdentifier("chat.bot.\(bot.id)")
        }
    }
}

/// A bot as a portrait card: its picture (or a designed placeholder) fills it, the name and one line over a gradient at the
/// bottom, and small badges for a tester bot, a gem lock or an update.
struct ChatBotCard: View {
    let bot: ChatBot
    let availability: ChatBotAvailability
    var body: some View {
        let color = ChatAvatar.color(bot)
        ChatBotCover(bot: bot)
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(bot.name.text).font(.headline).foregroundStyle(.white).lineLimit(2)
                    if let summary = bot.summary, !summary.isEmpty {
                        Text(summary.text).font(.caption).foregroundStyle(.white.opacity(0.85)).lineLimit(2)
                    }
                    switch availability {
                    case .available: EmptyView()
                    case .locked:
                        Label(L10n.text("chat.card.locked"), systemImage: "lock.fill").font(.caption2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(color.opacity(0.9), in: Capsule()).padding(.top, 3)
                    case .needsUpdate:
                        Label(L10n.text("chat.card.update"), systemImage: "arrow.down.app").font(.caption2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(Color.orange.opacity(0.9), in: Capsule()).padding(.top, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.top, 36).padding(.bottom, 12)
                .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.55), .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .topLeading) {
                if !bot.safe {
                    Text(L10n.text("chat.tester")).font(.caption2.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Color.orange, in: Capsule()).padding(10)
                }
            }
            .saturation(availability == .needsUpdate ? 0.4 : 1)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}

/// The card's picture: the bot's avatar filling it, or its colour as a deep gradient under a soft light with its initial
/// large and a faint echo of a speech bubble, so a bot without a picture still looks made on purpose.
struct ChatBotCover: View {
    let bot: ChatBot
    var body: some View {
        let color = ChatAvatar.color(bot)
        let hex = bot.color ?? "5856D6"
        Rectangle()
            .fill(LinearGradient(colors: [LabShopStyle.shade(hex, 0.25), color, LabShopStyle.shade(hex, -0.5)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                GeometryReader { proxy in
                    let side = proxy.size.width
                    ZStack {
                        RadialGradient(colors: [.white.opacity(0.3), .white.opacity(0)], center: UnitPoint(x: 0.2, y: 0.1), startRadius: 0, endRadius: side)
                        Image(systemName: "bubble.left.fill").font(.system(size: side * 0.9)).foregroundStyle(.white.opacity(0.07))
                            .rotationEffect(.degrees(-12)).offset(x: side * 0.32, y: side * 0.05)
                        Text(String(bot.name.text.prefix(1))).font(.system(size: side * 0.42, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.95)).shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                            .offset(y: -side * 0.12)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
            .overlay {
                if let url = bot.avatarURL { ChatRemoteImage(url: url) }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

/// A picture from the network, filling its frame once loaded (cached by `ChatPictureCache`).
struct ChatRemoteImage: View {
    let url: URL
    @State private var image: UIImage?
    var body: some View {
        Color.clear
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) } }
            .clipped()
            .task(id: url) { image = await ChatPictureCache.shared.image(url) }
    }
}

/// A bot's picture, or its colour with the first letter of its name while there is none.
struct ChatAvatar: View {
    let bot: ChatBot
    var size: CGFloat = 36
    static func color(_ bot: ChatBot) -> Color { Color(labHex: bot.color ?? "5856D6") }
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Self.color(bot).opacity(0.8), Self.color(bot)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(String(bot.name.text.prefix(1))).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(.white)
            if let url = bot.avatarURL {
                ChatRemoteImage(url: url)
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityHidden(true)
    }
}
