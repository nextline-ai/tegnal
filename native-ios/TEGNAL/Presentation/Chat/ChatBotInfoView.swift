import SwiftUI

/// A character's own page: where a card leads, and what "챗봇 정보" opens from a conversation. The cover large at the top
/// fading into the page, the name, line, badges and hashtags, then this bot's conversations, its introduction, the
/// start to begin with and its play guide, and the settings for this character. One action stays pinned at the bottom:
/// talk (or carry on), or what stands in the way (gems, an update, the code, a pause).
/// Laid out as the lab shop's product page is: art first, a big title, quiet chips, Markdown in a card, the action bar.
struct ChatBotPage: View {
    enum Mode: Equatable {
        /// Pushed from the 캐릭터 tab: talking pushes the conversation.
        case browse
        /// Presented over this conversation: talking returns to it.
        case over(UUID)
    }

    let botID: String
    let chat: ChatStore
    var mode: Mode = .browse
    /// Opens a conversation: pushes it (browse) or switches the one underneath to it (over).
    let open: (UUID) -> Void
    @State private var lab = LabStore.shared
    @State private var name = ""
    @State private var showingModels = false
    @State private var enteringCode = false
    @State private var shopItem: ShopItemID?
    @State private var deleting: ChatThread?
    /// How far the hero has scrolled away (0 while it is in full view, 1 once it is gone): the top edge gets a surface.
    @State private var scrolled: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var sizeClass

    /// The text column on iPad and Mac: as wide as the novel page.
    static let column: CGFloat = 640

    private var bot: ChatBot? { chat.bot(botID) }
    private var tint: Color { bot.map(ChatAvatar.color) ?? .indigo }
    private var threads: [ChatThread] { chat.threads(of: botID) }

    var body: some View {
        Group {
            if let bot { page(bot) }
            else { ContentUnavailableView(L10n.text("chat.error.bot"), systemImage: "person.crop.circle.badge.questionmark") }
        }
        .tint(tint)
        .onAppear { name = chat.customUserName(botID) ?? "" }
        .onDisappear { chat.setUserName(name, botID: botID) }
        .appSheet(isPresented: $showingModels) { if let bot { ChatModelSheet(chat: chat, bot: bot) } }
        .appSheet(isPresented: $enteringCode) { ChatCodeSheet(chat: chat) }
        .appSheet(item: $shopItem) { LabShopItemSheet(itemID: $0.id) }
        .alert(L10n.text("chat.delete.confirm"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L10n.text("chat.delete"), role: .destructive) { if let deleting { withAnimation(.snappy) { chat.deleteThread(deleting.id) } } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: { Text(L10n.text("chat.delete.message")) }
    }

    private func page(_ bot: ChatBot) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                ChatBotHero(bot: bot)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        let frame = proxy.frame(in: .scrollView)
                        return min(1, max(0, (-frame.minY - frame.height * 0.55) / 80))
                    } action: { scrolled = $0 }
                VStack(alignment: .leading, spacing: 22) {
                    heading(bot)
                    if !threads.isEmpty { previous(bot) }
                    if let description = bot.description, !description.isEmpty { about(description, bot: bot) }
                    if bot.starts.count > 1 { starts(bot) }
                    if let guide = chat.start(of: bot, in: nil)?.guide, !guide.isEmpty { playGuide(guide, bot: bot) }
                    // Nothing to set for a bot this app cannot run yet.
                    if availability(bot) != .needsUpdate { settings(bot) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, -56)
                .padding(.bottom, 24)
                .frame(maxWidth: Self.column)
                .frame(maxWidth: .infinity)
            }
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        .overlay(alignment: .top) {
            // Once the cover has gone, the text scrolls under a soft surface rather than the status bar.
            GeometryReader { proxy in
                Rectangle().fill(.bar)
                    .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                    .frame(height: proxy.safeAreaInsets.top + 24)
                    .ignoresSafeArea(edges: .top)
            }
            .opacity(scrolled)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar(bot) }
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .over = mode {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L10n.text("Close"))
                }
            }
        }
        .accessibilityIdentifier("chat.page")
    }

    // MARK: Heading

    private func heading(_ bot: ChatBot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let badges = self.badges(bot)
            if !badges.isEmpty {
                HStack(spacing: 6) {
                    ForEach(badges, id: \.text) { badge in
                        Label(badge.text, systemImage: badge.symbol).font(.caption.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(badge.color, in: Capsule())
                    }
                }
            }
            Text(bot.name.text).font(.system(size: 30, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("chat.page.name")
            if let summary = bot.summary, !summary.isEmpty {
                Text(chat.display(summary.text, bot: bot)).font(.system(size: 17)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !bot.hashtags.isEmpty {
                ChatFlowLayout(spacing: 6) {
                    ForEach(bot.hashtags, id: \.self) { tag in
                        Text("#" + tag).font(.footnote.weight(.semibold)).foregroundStyle(tint)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(tint.opacity(0.14), in: Capsule())
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func badges(_ bot: ChatBot) -> [(text: String, symbol: String, color: Color)] {
        var badges: [(String, String, Color)] = []
        if !bot.safe { badges.append((L10n.text("chat.tester"), "person.badge.key.fill", .orange)) }
        if bot.view == .novel { badges.append((L10n.text("chat.page.novel"), "book.fill", tint)) }
        switch availability(bot) {
        case .locked: badges.append((L10n.text("chat.card.locked"), "lock.fill", .gray))
        case .needsUpdate: badges.append((L10n.text("chat.card.update"), "arrow.down.app.fill", .orange))
        case .available: break
        }
        return badges.map { (text: $0.0, symbol: $0.1, color: $0.2) }
    }

    // MARK: Sections

    /// A titled card, as the shop's detail and the settings pages group things.
    private func card<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func previous(_ bot: ChatBot) -> some View {
        card(L10n.text("chat.page.previous")) {
            ForEach(Array(threads.prefix(5).enumerated()), id: \.element.id) { index, thread in
                if index > 0 { Divider().padding(.leading, 16) }
                ChatSwipeToDelete(delete: { deleting = thread }) {
                    Button { go(thread.id) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(chat.display(thread.preview, bot: bot)).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(ChatThreadRow.when(thread.updated)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if case .over(let current) = mode, current == thread.id {
                                Text(L10n.text("chat.page.current")).font(.caption.weight(.semibold)).foregroundStyle(tint)
                            }
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .accessibilityIdentifier("chat.page.thread.\(index)")
                .accessibilityAction(named: L10n.text("chat.delete")) { deleting = thread }
            }
        }
    }

    private func about(_ description: ChatText, bot: ChatBot) -> some View {
        card(L10n.text("chat.info.about")) {
            ChatRichText(text: chat.display(description.text, bot: bot), images: bot.images, tint: tint)
                .padding(16)
                .accessibilityIdentifier("chat.info.description")
        }
    }

    private func starts(_ bot: ChatBot) -> some View {
        let chosen = chat.start(of: bot, in: nil)?.id
        return VStack(alignment: .leading, spacing: 8) {
            card(L10n.text("chat.info.starts")) {
                ForEach(Array(bot.starts.enumerated()), id: \.element.id) { index, start in
                    if index > 0 { Divider().padding(.leading, 16) }
                    Button { withAnimation(.snappy) { chat.setStart(start.id, botID: bot.id) } } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: chosen == start.id ? "checkmark.circle.fill" : "circle")
                                .font(.title3).foregroundStyle(chosen == start.id ? AnyShapeStyle(tint) : AnyShapeStyle(.tertiary))
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(start.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                if !start.situation.isEmpty {
                                    Text(ChatImageTags.plain(chat.display(start.situation, bot: bot)))
                                        .font(.footnote).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen == start.id ? .isSelected : [])
                    .accessibilityIdentifier("chat.info.start.\(start.id)")
                }
            }
            Text(L10n.text("chat.info.startsFooterNext")).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }

    private func playGuide(_ guide: String, bot: ChatBot) -> some View {
        card(L10n.text("chat.page.guide")) {
            Label {
                ChatRichText(text: chat.display(guide, bot: bot), tint: tint).font(.subheadline)
            } icon: { Image(systemName: "lightbulb.fill").foregroundStyle(tint) }
            .padding(16)
            .accessibilityIdentifier("chat.guide")
        }
    }

    private func settings(_ bot: ChatBot) -> some View {
        card(L10n.text("chat.page.settings")) {
            row(symbol: "person.text.rectangle.fill", tint: .blue) {
                Text(L10n.text("chat.info.name"))
                Spacer(minLength: 12)
                TextField(chat.defaultUserName ?? bot.userName ?? L10n.text("chat.info.namePlaceholder"), text: $name)
                    .multilineTextAlignment(.trailing).foregroundStyle(.secondary)
                    .textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit { chat.setUserName(name, botID: bot.id) }
                    .onChange(of: name) { _, value in if value.count > ChatUserName.maximumLength { name = String(value.prefix(ChatUserName.maximumLength)) } }
                    .accessibilityIdentifier("chat.info.name")
            }
            Divider().padding(.leading, 57)
            row(symbol: "book.fill", tint: .orange) {
                Text(L10n.text("chat.view"))
                Spacer(minLength: 12)
                Picker(L10n.text("chat.view"), selection: Binding(get: { chat.view(for: bot) }, set: { chat.setView($0, botID: bot.id) })) {
                    Text(L10n.text("chat.view.chat")).tag(ChatView.chat)
                    Text(L10n.text("chat.view.novel")).tag(ChatView.novel)
                }
                .pickerStyle(.segmented).fixedSize()
                .accessibilityIdentifier("chat.page.view")
            }
            if bot.offersChoice {
                Divider().padding(.leading, 57)
                Button { showingModels = true } label: {
                    row(symbol: "cpu", tint: .indigo) {
                        Text(L10n.text("chat.more.model")).foregroundStyle(.primary)
                        Spacer(minLength: 12)
                        VStack(alignment: .trailing, spacing: 1) {
                            let pick = chat.choice(for: bot)
                            Text([pick.model.map(ChatModelName.name), pick.effort.map(ChatModelName.effort)].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                            if let cost = chat.cost(for: bot) {
                                Text(L10n.text("chat.credits.average", cost.formatted())).font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.page.model")
            }
        }
    }

    /// A settings row as the app's settings lay them out: the coloured tile, the title, then the value.
    private func row<Content: View>(symbol: String, tint: Color, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) {
            SettingsIconTile(symbol: symbol, tint: tint)
            content()
        }
        .padding(.horizontal, 16).frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    // MARK: The action

    private func availability(_ bot: ChatBot) -> ChatBotAvailability { ChatBotAvailability.of(bot, build: AppNotice.build, owns: lab.owns) }

    private func actionBar(_ bot: ChatBot) -> some View {
        VStack(spacing: 8) {
            actions(bot)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .frame(maxWidth: Self.column + 40)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @ViewBuilder private func actions(_ bot: ChatBot) -> some View {
        switch availability(bot) {
        case .locked(let product):
            wide(L10n.text("chat.page.unlock"), symbol: "lock.open.fill", prominent: true, id: "chat.page.shop") { shopItem = ShopItemID(id: product) }
            note(L10n.text("chat.list.locked"))
        case .needsUpdate:
            wide(L10n.text("notice.update"), symbol: "arrow.down.app.fill", prominent: true, id: "chat.page.update") { openURL(AppNotices.shared.storeURL) }
            note(L10n.text("chat.list.update"))
        case .available:
            if !bot.safe && !chat.unlocked && chat.list?.access != .open {
                wide(L10n.text("chat.code.title"), symbol: "key.fill", prominent: true, id: "chat.page.code") { enteringCode = true }
                note(L10n.text("chat.error.needsCode"))
            } else if chat.closed {
                wide(L10n.text("chat.page.talk"), symbol: "bubble.left.and.bubble.right.fill", prominent: true, id: "chat.page.talk", disabled: true) {}
                note(L10n.text("chat.list.closed"))
            } else {
                talk(bot)
            }
        }
    }

    @ViewBuilder private func talk(_ bot: ChatBot) -> some View {
        switch mode {
        case .over:
            HStack(spacing: 10) {
                newButton(bot)
                wide(L10n.text("chat.page.back"), symbol: "arrow.uturn.backward", prominent: true, id: "chat.page.back") { dismiss() }
            }
        case .browse:
            if let latest = threads.first {
                // The main action fills the bar; a new conversation sits beside it, smaller.
                HStack(spacing: 10) {
                    newButton(bot)
                    wide(L10n.text("chat.page.continue"), symbol: "bubble.left.and.bubble.right.fill", prominent: true, id: "chat.page.continue") { go(latest.id) }
                }
            } else {
                wide(L10n.text("chat.page.talk"), symbol: "bubble.left.and.bubble.right.fill", prominent: true, id: "chat.page.talk") { go(chat.newThread(bot: bot.id)) }
            }
        }
    }

    private func newButton(_ bot: ChatBot) -> some View {
        Button { go(chat.newThread(bot: bot.id)) } label: {
            Label(L10n.text("chat.new"), systemImage: "square.and.pencil")
                .font(.system(size: 16, weight: .semibold)).lineLimit(1)
                .frame(minHeight: 30).padding(.horizontal, 4)
        }
        .modifier(ChatPageButtonStyle(prominent: false))
        .buttonBorderShape(.capsule)
        .fixedSize()
        .accessibilityIdentifier("chat.page.new")
    }

    private func go(_ thread: UUID) {
        chat.setUserName(name, botID: botID)
        open(thread)
        if case .over = mode { dismiss() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    /// The bar's buttons, as the shop's: a wide glass capsule, prominent in the bot's colour for the main one.
    private func wide(_ title: String, symbol: String, prominent: Bool, id: String, disabled: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol)
                .font(.system(size: prominent ? 17 : 16, weight: prominent ? .bold : .semibold))
                .frame(maxWidth: .infinity).frame(minHeight: 30)
        }
        .modifier(ChatPageButtonStyle(prominent: prominent))
        .buttonBorderShape(.capsule)
        .disabled(disabled)
        .accessibilityIdentifier(id)
    }
}

/// Glass on iOS 26, bordered before, as the lab's buttons.
private struct ChatPageButtonStyle: ViewModifier {
    let prominent: Bool
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            if prominent { content.buttonStyle(.glassProminent).controlSize(.large) } else { content.buttonStyle(.glass).controlSize(.large) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent).controlSize(.large) } else { content.buttonStyle(.bordered).controlSize(.large) }
        }
    }
}

/// The cover large at the top of a bot's page: square art filling the width on a phone, stretching when pulled down, and
/// fading into the page below where the title begins. On a wide screen it stays at most 520 pt tall: the square sits in
/// the middle with its sides feathered into a blurred, dimmed copy of itself that fills the rest of the width.
struct ChatBotHero: View {
    let bot: ChatBot
    static let maximumHeight: CGFloat = 520
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { proxy in
            let pull = reduceMotion ? 0 : max(0, proxy.frame(in: .scrollView).minY)
            let width = proxy.size.width
            let height = proxy.size.height + pull
            let square = min(width, height)
            ZStack {
                if width > square + 1 {
                    ChatBotCover(bot: bot)
                        .frame(width: width, height: height)
                        .blur(radius: 40)
                        .overlay(Color.black.opacity(0.35))
                        .clipped()
                    ChatBotCover(bot: bot)
                        .frame(width: square, height: height)
                        .clipped()
                        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                                     .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                             startPoint: .leading, endPoint: .trailing))
                } else {
                    ChatBotCover(bot: bot).frame(width: width, height: height)
                }
            }
            .frame(width: width, height: height)
            .overlay(alignment: .bottom) {
                LinearGradient(stops: [.init(color: Color(uiColor: .systemGroupedBackground).opacity(0), location: 0),
                                       .init(color: Color(uiColor: .systemGroupedBackground).opacity(0.75), location: 0.6),
                                       .init(color: Color(uiColor: .systemGroupedBackground), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: min(220, proxy.size.height * 0.45))
            }
            .clipped()
            .offset(y: -pull)
        }
        .frame(height: nil)
        .modifier(ChatHeroHeight())
        .accessibilityHidden(true)
    }
}

/// Square while the width allows, at most `ChatBotHero.maximumHeight` tall.
private struct ChatHeroHeight: ViewModifier {
    @State private var width: CGFloat = 390
    func body(content: Content) -> some View {
        content
            .frame(height: min(width, ChatBotHero.maximumHeight))
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A row that slides left to show Delete, as list rows do, for rows in a scrolling page rather than a List.
struct ChatSwipeToDelete<Content: View>: View {
    let delete: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var offset: CGFloat = 0
    @GestureState private var drag: CGFloat = 0
    private let reveal: CGFloat = 88

    var body: some View {
        let shown = min(0, max(-reveal * 1.4, offset + drag))
        ZStack(alignment: .trailing) {
            Button(role: .destructive) { withAnimation(.snappy) { offset = 0 }; delete() } label: {
                Label(L10n.text("chat.delete"), systemImage: "trash.fill").labelStyle(.iconOnly).font(.title3)
                    .foregroundStyle(.white).frame(width: max(0, -shown)).frame(maxHeight: .infinity)
            }
            .background(Color.red)
            .opacity(shown < 0 ? 1 : 0)
            content()
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .offset(x: shown)
        }
        .clipped()
        .simultaneousGesture(
            DragGesture(minimumDistance: 16)
                .updating($drag) { value, state, _ in
                    if abs(value.translation.width) > abs(value.translation.height) * 1.5 { state = value.translation.width }
                }
                .onEnded { value in
                    guard abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                    withAnimation(.snappy) { offset = offset + value.translation.width < -reveal / 2 ? -reveal : 0 }
                }
        )
    }
}
