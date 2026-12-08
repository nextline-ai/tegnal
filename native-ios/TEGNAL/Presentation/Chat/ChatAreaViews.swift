import SwiftUI

// AI 챗봇 (beta) as its own space (§8.1): opened from image-mode settings over the whole screen, with its own dock of three
// tabs — 캐릭터, 채팅, 내 정보 — in the system's glass tab bar like the app's dock, tinted indigo as this area's own. The app's
// dock never shows inside; the area's dock steps aside inside a conversation.

/// The row in image-mode settings: it opens the chatbot area over everything. The cover itself is attached to the
/// settings page (`chatArea(isPresented:source:)`), not to this row: a List rebuilds its cells, and a cover hung on a cell
/// would be rebuilt with it, losing the area's tabs and conversation whenever anything inside presents a sheet.
struct ChatSettingsEntry: View {
    @Binding var open: Bool
    var body: some View {
        Button { open = true } label: {
            HStack {
                ChatSettingsLabel().foregroundStyle(.primary)
                Spacer(minLength: 8)
                // Where a NavigationLink row draws its chevron.
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).padding(.trailing, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("booru.chatLink")
    }
}

extension View {
    /// The chatbot area over everything, opened from `ChatSettingsEntry`.
    func chatArea(isPresented: Binding<Bool>, source: any BooruProviding) -> some View {
        appFullScreenCover(isPresented: isPresented) { ChatArea(source: source) }
    }
}

enum ChatAreaTab: Hashable { case characters, chats, me }

/// What a tab pushes: a bot's page, or a conversation.
enum ChatRoute: Hashable { case bot(String), thread(UUID) }

struct ChatArea: View {
    let source: any BooruProviding
    /// Opens this conversation instead of the character list. The task's pill uses it to come back to her.
    var opening: UUID? = nil
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var tab: ChatAreaTab = .characters
    @State private var characters: [ChatRoute] = []
    @State private var chats: [ChatRoute] = []
    /// The window's width: a wide one shows 채팅 as the list beside the open conversation.
    @State private var width: CGFloat = 0
    /// The conversation open beside the list; the newest when none was chosen.
    @State private var selectedThread: UUID?
    private var splits: Bool { LayoutClass.of(width: width).splits }

    var body: some View {
        let chat = env.chat
        Group {
            if #available(iOS 18.0, *) {
                TabView(selection: $tab) {
                    Tab(L10n.text("chat.tab.characters"), systemImage: "person.2.fill", value: ChatAreaTab.characters) { charactersTab(chat).background(SidebarStartsHidden()) }
                    Tab(L10n.text("chat.tab.chats"), systemImage: "bubble.left.and.bubble.right.fill", value: ChatAreaTab.chats) { chatsTab(chat).background(SidebarStartsHidden()) }
                    // Like Smart in viewing mode and the cheat sheet in the lab: the personal tab stands apart at the right end.
                    Tab(L10n.text("chat.tab.me"), systemImage: "person.crop.circle.fill", value: ChatAreaTab.me, role: LabTab.trailingRole) { meTab(chat).background(SidebarStartsHidden()) }
                }
            } else {
                TabView(selection: $tab) {
                    charactersTab(chat).tabItem { Label(L10n.text("chat.tab.characters"), systemImage: "person.2.fill") }.tag(ChatAreaTab.characters)
                    chatsTab(chat).tabItem { Label(L10n.text("chat.tab.chats"), systemImage: "bubble.left.and.bubble.right.fill") }.tag(ChatAreaTab.chats)
                    meTab(chat).tabItem { Label(L10n.text("chat.tab.me"), systemImage: "person.crop.circle.fill") }.tag(ChatAreaTab.me)
                }
            }
        }
        .tint(.indigo)
        .environment(\.locale, Locale(identifier: L10n.language))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityIdentifier("chat.area")
        .overlay {
            if env.chat.playThread != nil { ChatPet(place: .chat) }
        }
        .onAppear {
            if let opening { tab = .chats; selectedThread = opening; if chats.isEmpty { chats = [.thread(opening)] } }
        }
        .onChange(of: env.chat.handoff?.token) { _, _ in
            if env.chat.handoff != nil { dismiss() }
        }
    }

    private func charactersTab(_ chat: ChatStore) -> some View {
        NavigationStack(path: $characters) {
            // A card opens the character's page; talking starts there.
            ChatBotListView(chat: chat, open: { characters.append(.bot($0)) }, showMe: { tab = .me })
                .navigationTitle(L10n.text("chat.tab.characters"))
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("chat.close")
                    }
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 6) { Text(L10n.text("chat.title")).font(.headline); ChatBetaBadge() }
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: ChatRoute.self) { destination($0, chat) }
        }
    }

    @ViewBuilder private func chatsTab(_ chat: ChatStore) -> some View {
        if splits { chatsSplit(chat) } else { chatsStack(chat) }
    }

    /// As Messages lays out on iPad: the conversations on the left, the one open on the right with its own pushes.
    private func chatsSplit(_ chat: ChatStore) -> some View {
        let open = selectedThread.flatMap { id in chat.recentThreads.contains { $0.id == id } ? id : nil } ?? chat.recentThreads.first?.id
        return HStack(spacing: 0) {
            NavigationStack {
                ChatThreadsView(chat: chat, selected: Binding(get: { open }, set: { selectedThread = $0 })) { tab = .characters }
                    .navigationTitle(L10n.text("chat.tab.chats"))
            }
            .frame(width: width >= 1280 ? 400 : 360)
            Divider().ignoresSafeArea()
            NavigationStack {
                if let open {
                    ChatConversationView(chat: chat, thread: open, source: source, keepsTabBar: true)
                        .navigationDestination(for: ChatRoute.self) { destination($0, chat) }
                } else {
                    ContentUnavailableView(L10n.text("chat.threads.empty"), systemImage: "bubble.left.and.bubble.right")
                }
            }
            .id(open)
        }
    }

    private func chatsStack(_ chat: ChatStore) -> some View {
        NavigationStack(path: $chats) {
            ChatThreadsView(chat: chat) { tab = .characters }
                .navigationTitle(L10n.text("chat.tab.chats"))
                .navigationDestination(for: ChatRoute.self) { destination($0, chat) }
        }
    }

    private func meTab(_ chat: ChatStore) -> some View {
        NavigationStack { ChatMeView(chat: chat).navigationTitle(L10n.text("chat.tab.me")) }
    }

    @ViewBuilder private func destination(_ route: ChatRoute, _ chat: ChatStore) -> some View {
        switch route {
        case .thread(let id): ChatConversationView(chat: chat, thread: id, source: source)
        case .bot(let id): ChatBotPage(botID: id, chat: chat) { characters.append(.thread($0)) }
        }
    }
}

// MARK: - 채팅

/// The 채팅 tab: every conversation, newest first (§8.1). Swipe to delete.
struct ChatThreadsView: View {
    let chat: ChatStore
    /// Set beside an open conversation (a wide window): a row shows its conversation there and is marked while it does.
    var selected: Binding<UUID?>? = nil
    let browse: () -> Void
    @State private var deleting: ChatThread?
    var body: some View {
        let threads = chat.recentThreads
        Group {
            if threads.isEmpty {
                ContentUnavailableView {
                    Label(L10n.text("chat.threads.empty"), systemImage: "bubble.left.and.bubble.right")
                } description: { Text(L10n.text("chat.threads.emptyBody")) } actions: {
                    Button(L10n.text("chat.threads.browse"), action: browse).buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("chat.threads.browse")
                }
            } else {
                List {
                    ForEach(threads) { thread in
                        threadLink(thread)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { chat.deleteThread(thread.id) } label: { Label(L10n.text("chat.delete"), systemImage: "trash") }
                            }
                            .accessibilityIdentifier("chat.thread.\(thread.bot)")
                    }
                }
                .listStyle(.plain)
            }
        }
        .task { if chat.list == nil { await chat.refreshBots() } }
    }

    @ViewBuilder private func threadLink(_ thread: ChatThread) -> some View {
        if let selected {
            let chosen = selected.wrappedValue == thread.id
            Button { selected.wrappedValue = thread.id } label: { ChatThreadRow(chat: chat, thread: thread) }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .listRowBackground(chosen ? AnyView(Rectangle().fill(.tint.opacity(0.18))) : AnyView(Color.clear))
                .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
        } else {
            NavigationLink(value: ChatRoute.thread(thread.id)) { ChatThreadRow(chat: chat, thread: thread) }
        }
    }
}

/// A conversation in a list: avatar, bot name, when, and its last line.
struct ChatThreadRow: View {
    let chat: ChatStore
    let thread: ChatThread
    /// In one bot's own list: no avatar (the same everywhere), the start date as the title, and whether it is open now.
    var compact = false
    var current = false
    var body: some View {
        let bot = chat.bot(thread.bot)
        HStack(alignment: .top, spacing: 12) {
            if compact {
                Image(systemName: current ? "checkmark.circle.fill" : "bubble.left")
                    .font(.title3).foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 28).padding(.top, 2)
            } else if let bot { ChatAvatar(bot: bot, size: 52) }
            else {
                Circle().fill(Color.secondary.opacity(0.2)).frame(width: compact ? 40 : 52, height: compact ? 40 : 52)
                    .overlay { Image(systemName: "bubble.left").foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(compact ? L10n.text("chat.threads.started", thread.created.formatted(.dateTime.month().day().hour().minute()))
                                 : bot?.name.text ?? thread.botName ?? thread.bot)
                        .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Self.when(thread.updated)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(preview(bot)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            // The separator starts under the text, as in Messages.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func preview(_ bot: ChatBot?) -> String {
        let line = bot.map { chat.display(thread.preview, bot: $0) } ?? thread.preview
        return thread.previewMine ? L10n.text("chat.threads.mine", line) : line
    }

    /// Today: the time; this week: the weekday; before: the date.
    static func when(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day, days < 7 {
            return days == 1 ? L10n.text("chat.threads.yesterday") : date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.month().day())
    }
}

/// More → 대화 목록: this bot's conversations, to switch to one or start another.
struct ChatThreadPicker: View {
    let chat: ChatStore
    let botID: String
    let current: UUID
    let choose: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { choose(chat.newThread(bot: botID)); dismiss() } label: {
                        Label(L10n.text("chat.new"), systemImage: "square.and.pencil")
                    }
                }
                Section {
                    ForEach(chat.threads(of: botID)) { thread in
                        Button { choose(thread.id); dismiss() } label: {
                            ChatThreadRow(chat: chat, thread: thread, compact: true, current: thread.id == current)
                        }
                        .buttonStyle(.plain)
                        .swipeActions {
                            if thread.id != current {
                                Button(role: .destructive) { chat.deleteThread(thread.id) } label: { Label(L10n.text("chat.delete"), systemImage: "trash") }
                            }
                        }
                    }
                }
            }
            .navigationTitle(L10n.text("chat.more.threads")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 내 정보

/// The 내 정보 tab (§8.1, §9.3): tier and credits, the one code field, the default name, the notice, and the server's notice.
struct ChatMeView: View {
    let chat: ChatStore
    @State private var name = ""
    @State private var showingNotice = false
    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: chat.tier.isEmpty ? "person.fill" : "checkmark.seal.fill")
                            .font(.title3).foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(chat.tier.isEmpty ? Color.gray : Color.indigo, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.text("chat.me.tier")).font(.caption).foregroundStyle(.secondary)
                            Text(chat.tier.isEmpty ? L10n.text("chat.me.tierPlain") : chat.tier).font(.headline)
                                .accessibilityIdentifier("chat.me.tier")
                        }
                    }
                    if let credits = chat.credits { ChatCreditsMeter(credits: credits) }
                    else { Text(L10n.text("chat.me.creditsUnknown")).font(.subheadline).foregroundStyle(.secondary) }
                }
                .padding(.vertical, 6)
                if let credits = chat.credits, credits.bonus > 0 {
                    LabeledContent {
                        Text(L10n.text("chat.credits.count", credits.bonus.formatted())).monospacedDigit()
                    } label: {
                        Text(L10n.text("chat.me.bonus"))
                        if let expiry = credits.bonusExpiresAt {
                            Text(L10n.text("chat.me.bonusExpires", expiry.formatted(date: .long, time: .omitted)))
                        }
                    }
                    .accessibilityIdentifier("chat.me.bonus")
                }
            } footer: { Text(L10n.text("chat.me.creditsFooter")) }

            ChatCodeField(chat: chat)

            Section {
                TextField(L10n.text("chat.info.namePlaceholder"), text: $name)
                    .textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit { chat.setDefaultUserName(name) }
                    .onChange(of: name) { _, value in if value.count > ChatUserName.maximumLength { name = String(value.prefix(ChatUserName.maximumLength)) } }
                    .accessibilityIdentifier("chat.me.name")
            } header: { Text(L10n.text("chat.info.name")) } footer: { Text(L10n.text("chat.me.nameFooter")) }

            Section {
                Button { showingNotice = true } label: { Label(L10n.text("chat.me.notice"), systemImage: "hand.raised") }
                if let notice = chat.list?.notice, !notice.isEmpty {
                    Label { Text(notice.text).font(.subheadline).fixedSize(horizontal: false, vertical: true) } icon: {
                        Image(systemName: "megaphone.fill").foregroundStyle(.indigo)
                    }
                    .accessibilityIdentifier("chat.notice")
                }
            }
        }
        .onAppear { name = chat.state.defaultUserName ?? "" }
        .onDisappear { chat.setDefaultUserName(name) }
        .refreshable { await chat.refreshBots() }
        .task { await chat.refreshBots() }
        .sheet(isPresented: $showingNotice) { ChatNoticeView(chat: chat) }
    }

}

/// How the credits read in words.
enum ChatCreditText {
    /// The moment the week's credits come back, in the device's own time: "월요일 오전 12:00".
    static func reset(_ date: Date, now: Date = Date()) -> String {
        let within = date.timeIntervalSince(now) < 6 * 24 * 3600
        let day = within ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month().day().weekday(.abbreviated))
        return day + " " + date.formatted(date: .omitted, time: .shortened)
    }
}

/// This week's credits as a meter: left of the week's allowance, and when it starts again.
struct ChatCreditsMeter: View {
    let credits: ChatCredits
    var body: some View {
        let fraction = credits.weekly > 0 ? Double(credits.weeklyLeft) / Double(credits.weekly) : 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("chat.me.week")).font(.subheadline.weight(.semibold))
                Spacer()
                (Text(credits.weeklyLeft.formatted()).font(.title3.weight(.semibold).monospacedDigit())
                 + Text(" / " + credits.weekly.formatted()).font(.subheadline.monospacedDigit()).foregroundColor(.secondary))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.indigo.opacity(0.15))
                    Capsule().fill(fraction < 0.15 ? Color.orange : Color.indigo).frame(width: max(fraction > 0 ? 6 : 0, proxy.size.width * fraction))
                }
            }
            .frame(height: 8)
            if let reset = credits.resetsAt {
                Text(L10n.text("chat.me.resets", ChatCreditText.reset(reset))).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat.me.resets")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.me.credits")
    }
}

// MARK: - 모델·추론

/// More → 모델·추론 (§8.4, §9.3): the models and reasoning levels a bot offers, each with its estimated credits for one
/// message given the other half of the pick, the current pair's estimate on top, and the credits left.
struct ChatModelSheet: View {
    let chat: ChatStore
    let bot: ChatBot
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let pick = chat.choice(for: bot)
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.text("chat.model.perMessage")).font(.subheadline).foregroundStyle(.secondary)
                        Text(chat.cost(for: bot).map { L10n.text("chat.credits.count", $0.formatted()) } ?? L10n.text("chat.credits.unknown"))
                            .font(.system(.largeTitle, design: .rounded).weight(.bold)).monospacedDigit()
                            .contentTransition(.numericText())
                            .accessibilityIdentifier("chat.model.cost")
                    }
                    .padding(.vertical, 4)
                    .animation(.snappy, value: chat.cost(for: bot))
                }
                if bot.modelChoices.count > 1 {
                    Section(L10n.text("chat.model.models")) {
                        ForEach(bot.modelChoices, id: \.self) { model in
                            row(title: ChatModelName.name(model), detail: ChatModelName.trait(model), selected: model == pick.model,
                                cost: pick.effort.flatMap { bot.options?.cost(model: model, effort: $0) }) {
                                chat.setChoice(model: model, botID: bot.id)
                            }
                            .accessibilityIdentifier("chat.model.\(model)")
                        }
                    }
                }
                if bot.effortChoices.count > 1 {
                    Section {
                        ForEach(bot.effortChoices, id: \.self) { effort in
                            row(title: ChatModelName.effort(effort), detail: effortDetail(effort), selected: effort == pick.effort,
                                cost: pick.model.flatMap { bot.options?.cost(model: $0, effort: effort) }) {
                                chat.setChoice(effort: effort, botID: bot.id)
                            }
                            .accessibilityIdentifier("chat.effort.\(effort)")
                        }
                    } header: { Text(L10n.text("chat.model.efforts")) }
                }
                Section {
                    if let credits = chat.credits {
                        LabeledContent(L10n.text("chat.model.left"), value: L10n.text("chat.credits.count", credits.left.formatted()))
                            .monospacedDigit()
                            .accessibilityIdentifier("chat.model.left")
                    }
                } footer: { Text(L10n.text("chat.model.footer")) }
            }
            .tint(ChatAvatar.color(bot))
            .navigationTitle(L10n.text("chat.more.model")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func effortDetail(_ id: String) -> String? {
        ["low", "medium", "high"].contains(id) ? L10n.text("chat.effort.\(id).detail") : nil
    }

    private func row(title: String, detail: String?, selected: Bool, cost: Int?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(selected ? .semibold : .regular)).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                Text(cost.map { L10n.text("chat.credits.average", $0.formatted()) } ?? "–").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint).opacity(selected ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
