import SwiftUI

// AI 챗봇 (beta): the settings row, the invite-code gate, the one-time notice and the bot list (`docs/features/chatbots.md` §5).

/// The row under Challenge Roulette in image-mode settings: the same tile and label as its neighbours; the beta badge is
/// the row's trailing value, where other rows show theirs.
struct ChatSettingsLabel: View {
    var body: some View {
        // `ellipsis.message.fill` is about as wide as its neighbours' symbols (dice, server rack); the two-bubble symbol
        // used before filled the tile edge to edge at the shared scale.
        LabeledContent {
            ChatBetaBadge()
        } label: {
            Label { Text(L10n.text("chat.title")).foregroundStyle(.primary) } icon: { SettingsIconTile(symbol: "ellipsis.message.fill", tint: .indigo) }
        }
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

// MARK: - Codes

/// One field for every code (§9.2): a tier code switches this device's tier (opening tester bots), a coupon adds bonus
/// credits once. Says what the code did, or why it did nothing.
struct ChatCodeField: View {
    let chat: ChatStore
    var focusOnAppear = false
    /// The footer before a code is tried; the chat's own when nil.
    var hint: String?
    var done: (() -> Void)?
    @State private var code = ""
    @FocusState private var focused: Bool

    var body: some View {
        Section {
            HStack(spacing: 10) {
                TextField(L10n.text("chat.code.field"), text: $code)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done).focused($focused)
                    .onSubmit(apply)
                    .onChange(of: code) { _, value in if !value.isEmpty { chat.clearRedeemResult() } }
                    .accessibilityIdentifier("chat.code")
                if chat.redeeming { ProgressView() }
                else {
                    Button(L10n.text("chat.code.apply"), action: apply)
                        .buttonStyle(.borderless).fontWeight(.semibold)
                        .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("chat.codeApply")
                }
            }
        } header: { Text(L10n.text("chat.code.title")) } footer: {
            if let error = chat.redeemError {
                Label(error.localizedDescription, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .accessibilityIdentifier("chat.codeError")
            } else if let done = chat.redeemed, done.kind != nil {
                Label(Self.result(done), systemImage: done.kind == .coupon ? "gift.fill" : "checkmark.seal.fill").foregroundStyle(.green)
                    .accessibilityIdentifier("chat.codeResult")
            } else {
                Text(hint ?? L10n.text("chat.code.hint"))
            }
        }
        .onAppear {
            if focusOnAppear { focused = true }
            chat.clearRedeemResult()
            #if DEBUG
            if code.isEmpty, let draft = ChatUITestSupport.codeDraft { code = draft }
            #endif
        }
    }

    static func result(_ answer: ChatClient.Registration) -> String {
        switch answer.kind {
        case .coupon:
            let credits = answer.granted ?? 0, pages = answer.pages ?? 0
            if pages > 0 {
                return credits > 0 ? L10n.text("chat.code.couponAndPages", credits.formatted(), pages.formatted()) : L10n.text("chat.code.pages", pages.formatted())
            }
            let granted = L10n.text("chat.code.coupon", credits.formatted())
            return answer.expiresAt.map { granted + " " + L10n.text("chat.code.couponUntil", $0.formatted(date: .long, time: .omitted)) } ?? granted
        case .tier: return answer.tier.isEmpty ? L10n.text("chat.code.tierPlain") : L10n.text("chat.code.tier", answer.tier)
        case nil: return ""
        }
    }

    private func apply() {
        Task {
            if await chat.redeem(code: code) {
                code = ""
                if let done { try? await Task.sleep(for: .seconds(1.2)); done() }
            }
        }
    }
}

/// The code field on its own, for a tester bot that asked for a code mid-conversation.
struct ChatCodeSheet: View {
    let chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section { } footer: { Text(L10n.text("chat.code.body")) }
                ChatCodeField(chat: chat, focusOnAppear: true) { if chat.unlocked { dismiss() } }
            }
            .navigationTitle(L10n.text("chat.code.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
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

/// The 캐릭터 tab (§8.1): the bots as a grid of cards. A card opens the bot's latest conversation (or a new one); a locked
/// one opens its shop item, an outdated one the App Store.
struct ChatBotListView: View {
    let chat: ChatStore
    let open: (String) -> Void
    /// Goes to 내 정보, where the code is entered.
    let showMe: () -> Void
    @State private var lab = LabStore.shared
    var body: some View {
        Group {
            if let list = chat.list {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        banners(list)
                        // Two columns on a phone, more as the width grows (iPad, Mac).
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 14, alignment: .top)], spacing: 18) {
                            ForEach(list.bots) { bot in card(bot) }
                        }
                        if list.bots.isEmpty {
                            ContentUnavailableView(L10n.text("chat.list.empty"), systemImage: "bubble.left.and.bubble.right")
                        }
                        if !chat.unlocked {
                            Button(action: showMe) {
                                Label(L10n.text("chat.code.hintShort"), systemImage: "key.fill").font(.footnote.weight(.medium))
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 8)
                            .accessibilityIdentifier("chat.enterCode")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .task { await chat.refreshBots() }
    }

    @ViewBuilder private func banners(_ list: ChatBotList) -> some View {
        if list.access == .closed {
            banner("pause.circle.fill", L10n.text("chat.list.closed"), tint: .orange).accessibilityIdentifier("chat.closed")
        }
        if chat.offline {
            banner("wifi.slash", L10n.text("chat.list.offline"), tint: .secondary).accessibilityIdentifier("chat.offline")
        }
    }

    private func banner(_ symbol: String, _ text: String, tint: Color) -> some View {
        Label { Text(text).font(.subheadline).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// Tapping a card opens the bot's page, whatever its state: the page says what can be done (talk, buy, update).
    private func card(_ bot: ChatBot) -> some View {
        Button { open(bot.id) } label: { ChatBotCard(bot: bot, availability: ChatBotAvailability.of(bot, build: AppNotice.build, owns: lab.owns)) }
            .buttonStyle(ChatCardPressStyle())
            .accessibilityIdentifier("chat.bot.\(bot.id)")
    }
}

/// A card pressed: it sinks a little.
struct ChatCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1).animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

/// A bot as a card (§9.3): its square picture (or a designed placeholder) on top, small badges in the picture's corners
/// (tester, gem lock, update), and the name and its line below, never over the picture.
struct ChatBotCard: View {
    let bot: ChatBot
    let availability: ChatBotAvailability
    var body: some View {
        let color = ChatAvatar.color(bot)
        VStack(alignment: .leading, spacing: 8) {
            ChatBotCover(bot: bot)
                .aspectRatio(1, contentMode: .fit)
                .saturation(availability == .needsUpdate ? 0.4 : 1)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                .overlay(alignment: .topLeading) {
                    if !bot.safe { badge(Text(L10n.text("chat.tester")), fill: .orange) }
                }
                .overlay(alignment: .bottomLeading) {
                    switch availability {
                    case .available: EmptyView()
                    case .locked: badge(Text(Image(systemName: "lock.fill")) + Text(" ") + Text(L10n.text("chat.card.locked")), fill: color)
                    case .needsUpdate: badge(Text(Image(systemName: "arrow.down.app")) + Text(" ") + Text(L10n.text("chat.card.update")), fill: .orange)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(bot.name.text).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                Text(bot.summary?.text ?? " ").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func badge(_ text: Text, fill: Color) -> some View {
        text.font(.caption2.weight(.bold)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2.5)
            .background(fill.opacity(0.92), in: Capsule())
            .padding(8)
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
                        Text(String(bot.name.text.prefix(1))).font(.system(size: side * 0.4, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white.opacity(0.95)).shadow(color: .black.opacity(0.2), radius: 10, y: 4)
                            .offset(y: -side * 0.02)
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
