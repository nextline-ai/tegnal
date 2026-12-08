import SwiftUI

/// One episode, played full screen: the disaster and the choice, the tool, then the card's engraving.
struct LabEpisodeView: View {
    let episode: LabEpisode
    @Environment(\.dismiss) private var dismiss
    private var store: LabStore { LabStore.shared }

    enum Phase: Int { case choice, tool, engrave, gems, season }
    @State private var phase = Phase.choice
    /// The choice picked, shown with its verdict until the learner goes back to the choices.
    @State private var picked: Int?
    @State private var hungNow: [String] = []
    @State private var passed = false
    @State private var toolRun = 0
    @State private var started = Date()
    @State private var engraving: LabEngraving?
    /// A 망작 just won, shown over the chat until the learner has looked at it.
    @State private var won: LabFail?
    /// Choices pressed in this visit. They can be pressed again, but are drawn dimmed.
    @State private var tried: Set<Int> = []
    /// Counts wrong answers; each one washes the screen red for a moment.
    @State private var mistakes = 0

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .choice: choiceStage.transition(.opacity)
                case .tool: toolStage.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                case .engrave: LabEngraveView(episode: episode, engraving: engraving, seconds: Date().timeIntervalSince(started), hung: hungNow) { closeEngraving() }
                    .transition(.opacity)
                case .gems:
                    if let engraving { LabGemsView(engraving: engraving) { closeGems() }.transition(.opacity) }
                case .season:
                    if let number = engraving?.season, let season = store.course.seasons.first(where: { $0.number == number }) {
                        LabSeasonCompleteView(season: season) { dismiss() }.transition(.opacity)
                    }
                }
            }
            .siriOnScreen(episode: episode.id)
            .toolbar {
                if phase == .choice || phase == .tool {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }
                            .accessibilityLabel(L10n.text("Close")).accessibilityIdentifier("lab.episode.close")
                    }
                    ToolbarItem(placement: .principal) { progress }
                    if phase == .tool {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { toolRun += 1; passed = false } label: { Image(systemName: "arrow.counterclockwise") }
                                .accessibilityLabel(L10n.text("lab.tool.again")).accessibilityIdentifier("lab.tool.again")
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .overlay { LabMistakeWash(count: mistakes) }
        .overlay {
            if let won { LabFailReveal(fail: won) { self.won = nil }.transition(.identity) }
        }
        .environment(\.labMistake) { mistakes += 1; LabHaptic.miss() }
        .labLines()
        // The rating prompt waits until this screen closes.
        .storeReviewPlay()
    }

    /// After the card is put in the deck: the 보석 it paid on a page of their own, then the season's page when this card finished
    /// it, else back to the deck.
    private func closeEngraving() {
        if (engraving?.total ?? 0) > 0, store.pays {
            withAnimation(.easeInOut(duration: 0.45)) { phase = .gems }
        } else {
            closeGems()
        }
    }

    private func closeGems() {
        guard engraving?.season != nil else { return dismiss() }
        withAnimation(.easeInOut(duration: 0.5)) { phase = .season }
    }

    /// Four short bars: disaster, choice, tool, engraving.
    private var progress: some View {
        let reached = phase == .choice ? (picked == nil ? 1 : 2) : phase == .tool ? 3 : 4
        return HStack(spacing: 4) {
            ForEach(0..<4, id: \.self) { index in
                Capsule().fill(index < reached ? Color.primary : Color.secondary.opacity(0.3)).frame(height: 4)
            }
        }
        .frame(width: 150)
        .accessibilityElement().accessibilityLabel(L10n.text("lab.episode.step", String(reached), "4"))
    }

    // MARK: The disaster and the choice

    private var choiceStage: some View {
        let choice = picked.map { episode.choices[$0] }
        return GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    LabBubble(text: choice.flatMap { $0.fail == nil ? nil : episode.disaster.ask.text + "\n+ " + $0.text.text } ?? episode.disaster.ask.text, mine: true)
                    LabBubble(text: choice?.fail?.reply.text ?? episode.disaster.reply.text)
                        .id(picked)
                        .transition(.opacity)
                    Spacer(minLength: 28)
                    Group {
                        if let index = picked, let choice { verdict(index, choice) } else { opening }
                    }
                    .padding(.bottom, 12)
                }
                .padding(.horizontal, 20).padding(.top, 12)
                .frame(minHeight: proxy.size.height, alignment: .top)
                // An episode reads as a phone's chat on any window: a card's width, in the middle.
                .frame(maxWidth: LabDeckView.column).frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.25), value: picked)
            }
            // On a short screen the choices stay in view; the chat above scrolls.
            .defaultScrollAnchor(.bottom)
        }
    }

    private var opening: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(episode.disaster.verdict.text).font(LabFont.voice(29)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("lab.disaster")
                Text(episode.disaster.question.text).font(.system(size: 15)).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                ForEach(episode.choices.indices, id: \.self) { index in
                    let seen = seen(index)
                    Button { pick(index) } label: {
                        HStack(spacing: 10) {
                            Text(episode.choices[index].text.text).font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            // Already pressed: it can be pressed again, but reads as done.
                            if seen { Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)) }
                        }
                        .padding(.vertical, 6)
                    }
                    .labSecondary().buttonBorderShape(.roundedRectangle(radius: 18))
                    .opacity(seen ? 0.42 : 1)
                    .accessibilityValue(seen ? L10n.text("lab.choice.seen") : "")
                    .accessibilityIdentifier("lab.choice.\(index)")
                }
            }
        }
        .transition(.opacity)
    }

    private func verdict(_ index: Int, _ choice: LabChoice) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                if choice.isRight {
                    LabTag(text: L10n.text("lab.pass"), color: LabPalette.pass)
                } else if let fail = episode.fails.first(where: { $0.choice == choice.text }) {
                    LabTag(text: L10n.text("lab.fail.hung", String(format: "%02d", store.number(fail))), color: LabPalette.fail)
                        .accessibilityIdentifier("lab.fail.tag")
                }
                Text(choice.verdict.text).font(LabFont.voice(25)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lab.verdict")
                if let why = choice.why { Text(why.text).font(.system(size: 15)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            HStack(spacing: 8) {
                Button { withAnimation(.spring(duration: 0.45, bounce: 0.1)) { picked = nil } } label: {
                    Text(L10n.text(choice.isRight ? "lab.choice.seeFails" : "lab.choice.tryOthers")).frame(maxWidth: .infinity)
                }
                .labSecondary().buttonBorderShape(.roundedRectangle(radius: 18))
                .accessibilityIdentifier("lab.choice.back")
                if choice.isRight {
                    Button { withAnimation(.spring(duration: 0.55, bounce: 0.12)) { phase = .tool } } label: { Text(L10n.text("lab.choice.tryIt")).frame(maxWidth: .infinity) }
                        .labPrimary().buttonBorderShape(.roundedRectangle(radius: 18))
                        .accessibilityIdentifier("lab.choice.next")
                }
            }
        }
        .transition(.opacity)
    }

    /// A choice pressed before: in this visit, a trap whose 망작 already hangs, or the right one of a card already engraved.
    private func seen(_ index: Int) -> Bool {
        if tried.contains(index) { return true }
        let choice = episode.choices[index]
        if choice.isRight { return store.earned(episode) }
        return episode.fails.first { $0.choice == choice.text }.map(store.hung) ?? false
    }

    private func pick(_ index: Int) {
        let choice = episode.choices[index]
        tried.insert(index)
        if choice.isRight {
            LabHaptic.pass()
        } else if let fail = episode.fails.first(where: { $0.choice == choice.text }) {
            // No penalty: a red wash, a quiet tag, and the 망작 goes up in the gallery.
            mistakes += 1
            LabHaptic.miss()
            if store.hang(fail) {
                hungNow.append(fail.id)
                // Won for the first time: the answer is read in the chat first, then the 망작 comes up as a card won.
                Task { try? await Task.sleep(for: .milliseconds(650)); won = fail }
            }
        }
        withAnimation(.spring(duration: 0.45, bounce: 0.15)) { picked = index }
        // The verdict replaces the choices; VoiceOver hears it at once.
        let tag = choice.isRight ? L10n.text("lab.pass")
            : episode.fails.first(where: { $0.choice == choice.text }).map { L10n.text("lab.fail.hung", String(format: "%02d", store.number($0))) } ?? ""
        AccessibilityNotification.Announcement([tag, choice.verdict.text].filter { !$0.isEmpty }.joined(separator: ". ")).post()
    }

    // MARK: The tool

    private var toolStage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(episode.tool.title.text).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                    if let hint = episode.tool.hint { Text(hint.text).font(.system(size: 15)).foregroundStyle(.secondary) }
                }
                LabToolView(tool: episode.tool, passed: $passed).id(toolRun)
                    // A pass is felt as a tap and shown as a button rising; VoiceOver hears it.
                    .onChange(of: passed) { _, passed in
                        if passed { AccessibilityNotification.Announcement(L10n.text("lab.pass") + ". " + L10n.text(store.earned(episode) ? "lab.tool.finish" : "lab.tool.engrave")).post() }
                    }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
            .frame(maxWidth: LabDeckView.column).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Group {
                if passed {
                    Button {
                        engraving = store.engrave(episode, failsHung: hungNow.count)
                        withAnimation(.easeInOut(duration: 0.45)) { phase = .engrave }
                    } label: { Text(L10n.text(store.earned(episode) ? "lab.tool.finish" : "lab.tool.engrave")).frame(maxWidth: .infinity) }
                        .labPrimary().buttonBorderShape(.roundedRectangle(radius: 18))
                        .accessibilityIdentifier("lab.tool.engrave")
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    Text(L10n.text("lab.tool.pending")).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: LabDeckView.column).frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemBackground))
            .animation(.snappy, value: passed)
        }
    }
}

// MARK: - The engraving

/// The reward: the blank card turns over in one movement and comes up in its season's colour, its line is pressed in one letter
/// at a time, light crosses it once, and only then the numbers settle in below. The longest moment in the lab.
struct LabEngraveView: View {
    let episode: LabEpisode
    let engraving: LabEngraving?
    let seconds: TimeInterval
    let hung: [String]
    let done: () -> Void
    private var store: LabStore { LabStore.shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var angle: Double = 0
    @State private var revealed: Double = 0
    @State private var sheen: Double = 0
    @State private var settled = false
    @State private var shownRate: Int?

    var body: some View {
        let line = episode.card.line.text
        let season = store.course.season(of: episode)
        GeometryReader { proxy in
            let height = min(352, max(250, proxy.size.height * 0.5))
            // A plain scroll view rather than a list: a list row clips the card while it turns, and the rows below it would sit in front.
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 6) {
                        Text(String(format: "%d:%02d · ", Int(seconds) / 60, Int(seconds) % 60) + L10n.text("lab.engrave.done"))
                            .font(LabFont.number(12)).tracking(1.2).foregroundStyle(.secondary)
                        Text(engraving?.first == false ? L10n.text("lab.engrave.again") : L10n.text("lab.engrave.title", LabOrdinal.text(max(1, store.earnedCards.count))))
                            .font(.system(size: 24, weight: .bold)).multilineTextAlignment(.center)
                            .accessibilityIdentifier("lab.engrave.title")
                    }
                    .frame(maxWidth: .infinity)
                    LabFlip(angle: angle) {
                        LabCardFace(serial: episode.serial + " · " + L10n.text("lab.card.blank"), title: episode.title.text, state: .blank, large: true)
                    } back: {
                        LabCardFace(serial: episode.serial, title: episode.title.text, line: line, color: store.course.color(episode), state: .earned,
                                    footer: [episode.label, season.map { L10n.text("lab.season", String($0.number)) }].compactMap { $0 }.joined(separator: " · "),
                                    date: (store.engraved(episode) ?? LabStore.now).labStamp, engraved: revealed, large: true)
                            .overlay { LabSheen(progress: sheen).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)) }
                    }
                    .frame(width: height * 280 / 352, height: height)
                    .labCardShadow(angle > 90 ? Color(labHex: store.course.color(episode)).opacity(0.5) : .black.opacity(0.25), radius: 28, y: 16)
                    .zIndex(1)
                    .accessibilityElement().accessibilityLabel(line)
                    .accessibilityIdentifier("lab.engrave.card")

                    if let engraving, settled {
                        rows(engraving).transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 24)
                .frame(maxWidth: LabDeckView.column).frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 8) {
                LabShareCard(episode: episode).labSecondary().buttonBorderShape(.roundedRectangle(radius: 18))
                Button(action: done) { Text(L10n.text("lab.engrave.put")).frame(maxWidth: .infinity) }
                    .labPrimary().buttonBorderShape(.roundedRectangle(radius: 18))
                    .accessibilityIdentifier("lab.engrave.put")
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: LabDeckView.column).frame(maxWidth: .infinity)
            .opacity(settled ? 1 : 0)
            .offset(y: settled ? 0 : 24)
            // Not there until it shows: no tap and no VoiceOver focus on a button still invisible.
            .allowsHitTesting(settled)
            .accessibilityHidden(!settled)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .task { await play(line) }
    }

    /// The rate, the 보석 and the 망작, grouped as a stock inset list draws them.
    private func rows(_ engraving: LabEngraving) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.course.info.gauge.text)
                Spacer()
                Text("\(engraving.before)% → ").font(LabFont.number(17)).foregroundStyle(.secondary)
                Text("\(shownRate ?? engraving.before)%").font(LabFont.number(17)).foregroundStyle(LabPalette.gauge)
                    .contentTransition(.numericText(value: Double(shownRate ?? engraving.before)))
            }
            .rowPadding()
            .accessibilityElement(children: .combine).accessibilityIdentifier("lab.engrave.rate")
            // An imported course pays no 보석, so it has no row for it.
            if store.pays {
                Divider()
                // What paid; the balance climbs on the page that follows.
                HStack {
                    Text(store.shop.currency.text)
                    Spacer()
                    Text("+\(engraving.total)").font(LabFont.number(15)).foregroundStyle(LabPalette.gauge)
                    Text(engraving.seasonReward > 0
                         ? L10n.text("lab.engrave.gemsSeason", String(engraving.cardReward), String(engraving.failReward), String(engraving.seasonReward))
                         : L10n.text("lab.engrave.gemsDetail", String(engraving.cardReward), String(engraving.failReward)))
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .rowPadding()
                .accessibilityElement(children: .combine).accessibilityIdentifier("lab.engrave.income")
            }
            Divider()
            HStack {
                Text(L10n.text("lab.engrave.fails"))
                Spacer()
                Text(L10n.text("lab.count.pieces", String(engraving.failsHung))).font(LabFont.number(15)).foregroundStyle(LabPalette.fail)
                Text(engraving.failsLeft == 0 ? L10n.text("lab.engrave.allFails") : L10n.text("lab.engrave.failsLeft", String(engraving.failsLeft)))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .rowPadding()
            .accessibilityElement(children: .combine)
        }
        .padding(.leading, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func play(_ line: String) async {
        let count = Double(line.count)
        if reduceMotion {
            angle = 180; revealed = count + 1; settled = true; shownRate = engraving?.after
            return
        }
        try? await Task.sleep(for: .milliseconds(450))
        LabHaptic.snap()
        // One unbroken turn: the paper goes edge-on and comes round as the coloured card, settling with a small give.
        withAnimation(.spring(duration: 1.05, bounce: 0.14)) { angle = 180 }
        try? await Task.sleep(for: .milliseconds(950))
        // The line is pressed in one letter at a time, felt as a run of soft taps.
        let step = 0.075
        withAnimation(.linear(duration: count * step + 0.2)) { revealed = count + 1 }
        for (index, character) in line.enumerated() {
            if character != " " { LabHaptic.press(index % 2 == 0 ? 0.75 : 0.55) }
            try? await Task.sleep(for: .seconds(step))
        }
        withAnimation(.easeInOut(duration: 0.9)) { sheen = 1 }
        try? await Task.sleep(for: .milliseconds(350))
        withAnimation(.spring(duration: 0.6, bounce: 0.18)) { settled = true }
        try? await Task.sleep(for: .milliseconds(250))
        withAnimation(.spring(duration: 1.2)) { shownRate = engraving?.after }
        if engraving?.first == true { LabHaptic.pass() }
    }
}

private extension View {
    func rowPadding() -> some View { padding(.trailing, 16).frame(minHeight: 50) }
}

/// Shares a picture of an engraved card.
struct LabShareCard: View {
    let episode: LabEpisode
    @State private var image: Image?
    var body: some View {
        Group {
            if let image {
                ShareLink(item: image, preview: SharePreview(episode.card.line.text, image: image)) { Image(systemName: "square.and.arrow.up").padding(.vertical, 2) }
            } else {
                Button {} label: { Image(systemName: "square.and.arrow.up").padding(.vertical, 2) }.disabled(true)
            }
        }
        .accessibilityLabel(L10n.text("lab.share"))
        .accessibilityIdentifier("lab.share")
        .task { image = render() }
    }

    @MainActor private func render() -> Image? {
        let store = LabStore.shared
        let card = LabCardFace(serial: episode.serial, title: episode.title.text, line: episode.card.line.text, color: store.course.color(episode), state: .earned,
                               footer: store.course.season(of: episode).map { L10n.text("lab.season", String($0.number)) },
                               date: store.engraved(episode)?.labStamp, large: true)
            .frame(width: 280, height: 352).padding(24).environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        return renderer.uiImage.map { Image(uiImage: $0) }
    }
}

// MARK: - A season finished

/// Shown once, right after the card that finishes a season is put in the deck: the season's cards fan out in their colours,
/// with what the season added up to and the season that opens next.
struct LabSeasonCompleteView: View {
    let season: LabSeason
    let done: () -> Void
    private var store: LabStore { LabStore.shared }
    @State private var fanned = false
    @State private var settled = false

    var body: some View {
        let course = store.course
        let cards = season.episodes.compactMap(course.episode)
        let fails = cards.flatMap(\.fails)
        let next = course.seasons.first { $0.opensAfter == season.number } ?? course.seasons.first { $0.number > season.number }
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            ZStack {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, episode in
                    let middle = Double(cards.count - 1) / 2
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(labHex: course.color(episode)))
                        .overlay(alignment: .topLeading) {
                            Text(episode.digits).font(LabFont.number(12)).foregroundStyle(.white.opacity(0.85)).padding(10)
                        }
                        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.75) }
                        .frame(width: 96, height: 136)
                        .rotationEffect(.degrees(fanned ? (Double(index) - middle) * 9 : 0), anchor: .bottom)
                        .offset(x: fanned ? (Double(index) - middle) * 34 : 0, y: fanned ? abs(Double(index) - middle) * 6 : 0)
                        .labCardShadow(.black.opacity(0.3), radius: 10, y: 6)
                }
            }
            .frame(height: 190)
            .scaleEffect(fanned ? 1 : 0.7)
            .opacity(fanned ? 1 : 0)
            .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text(L10n.text("lab.season.done", String(season.number))).font(.system(size: 13, weight: .bold)).tracking(1.4).foregroundStyle(LabPalette.pass)
                    .accessibilityIdentifier("lab.season.done")
                Text(season.title.text).font(LabFont.voice(28)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if let summary = season.summary { Text(summary.text).font(.system(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .padding(.horizontal, 28).padding(.top, 28)
            .opacity(settled ? 1 : 0).offset(y: settled ? 0 : 14)
            HStack(spacing: 0) {
                stat(L10n.text("lab.season.cards"), "\(cards.count)")
                Divider().frame(height: 36)
                stat(course.info.gauge.text, "\(store.rate)%")
                Divider().frame(height: 36)
                stat(L10n.text("lab.season.fails"), "\(fails.filter(store.hung).count)/\(fails.count)")
            }
            .padding(.vertical, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 20).padding(.top, 26)
            .opacity(settled ? 1 : 0)
            Spacer(minLength: 24)
            VStack(spacing: 10) {
                if let next {
                    Text(L10n.text("lab.season.next", String(next.number), next.title.text)).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text(L10n.text("lab.season.all")).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                }
                Button(action: done) { Text(L10n.text("lab.season.continue")).frame(maxWidth: .infinity) }
                    .labPrimary().buttonBorderShape(.roundedRectangle(radius: 18))
                    .accessibilityIdentifier("lab.season.continue")
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
            .opacity(settled ? 1 : 0)
        }
        .frame(maxWidth: LabDeckView.column)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .task {
            LabHaptic.pass()
            withAnimation(.spring(duration: 0.8, bounce: 0.25)) { fanned = true }
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeOut(duration: 0.5)) { settled = true }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(LabFont.number(19))
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 보석

/// The 보석 a card paid, on a page of its own after the card is put in the deck: a gem tile crossed once by light, the balance
/// rolling from before to now, what paid line by line, and how far the balance has come toward the next thing in the shop.
struct LabGemsView: View {
    let engraving: LabEngraving
    let done: () -> Void
    private var store: LabStore { LabStore.shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Bool
    @State private var counted: Bool
    @State private var listed: Bool
    @State private var sheen = 0.0

    /// `settled` starts the page at its end, for pictures of it.
    init(engraving: LabEngraving, settled: Bool = false, done: @escaping () -> Void) {
        self.engraving = engraving
        self.done = done
        _shown = State(initialValue: settled)
        _counted = State(initialValue: settled)
        _listed = State(initialValue: settled)
    }

    /// The cheapest thing on sale that is not owned yet and can be bought now or later.
    private var goal: LabShopItem? {
        store.shop.items
            .filter { $0.kind != "icon" && !$0.isRepeat && !$0.isSoon && $0.price != nil && !store.owns($0.id) && ($0.requires.map(store.owns) ?? true) }
            .min { ($0.price ?? 0) < ($1.price ?? 0) }
    }

    var body: some View {
        let after = store.balance, before = after - engraving.total
        let shownBalance = counted ? after : before
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            ZStack {
                RoundedRectangle(cornerRadius: 30, style: .continuous).fill(LabPalette.surface())
                Image(systemName: "diamond.fill").font(.system(size: 52, weight: .semibold)).foregroundStyle(LabPalette.gauge)
                    .symbolEffect(.bounce, value: counted)
            }
            .frame(width: 108, height: 108)
            .overlay { LabSheen(progress: sheen).clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous)) }
            .scaleEffect(shown ? 1 : 0.6).opacity(shown ? 1 : 0)
            .accessibilityHidden(true)
            Text(store.shop.currency.text).font(.system(size: 13, weight: .bold)).tracking(1.4).foregroundStyle(.secondary)
                .padding(.top, 24)
                .opacity(shown ? 1 : 0)
            Text(String(shownBalance)).font(LabFont.number(60)).monospacedDigit()
                .contentTransition(.numericText(value: Double(shownBalance)))
                .padding(.top, 2)
                .opacity(shown ? 1 : 0)
                .accessibilityIdentifier("lab.gems.balance")
            Text("+\(engraving.total)").font(LabFont.number(15)).foregroundStyle(LabPalette.gauge)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(LabPalette.gauge.opacity(0.14), in: Capsule())
                .scaleEffect(counted ? 1 : 0.8).opacity(counted ? 1 : 0)
                .accessibilityIdentifier("lab.gems.total")
            ledger.padding(.horizontal, 20).padding(.top, 28)
            if let goal { next(goal, before: before, after: after).padding(.horizontal, 20).padding(.top, 12) }
            Spacer(minLength: 24)
            Button(action: done) { Text(L10n.text("lab.season.continue")).frame(maxWidth: .infinity) }
                .labPrimary().buttonBorderShape(.roundedRectangle(radius: 18))
                .padding(.horizontal, 20).padding(.bottom, 10)
                .opacity(listed ? 1 : 0)
                .accessibilityIdentifier("lab.gems.continue")
        }
        .frame(maxWidth: LabDeckView.column)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lab.gems")
        .task {
            guard !counted else { return }
            guard !reduceMotion else { shown = true; counted = true; listed = true; return }
            withAnimation(.spring(duration: 0.6, bounce: 0.3)) { shown = true }
            try? await Task.sleep(for: .milliseconds(450))
            LabHaptic.pass()
            withAnimation(.spring(duration: 1.0, bounce: 0.15)) { counted = true }
            withAnimation(.easeInOut(duration: 0.9)) { sheen = 1 }
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.easeOut(duration: 0.45)) { listed = true }
        }
    }

    /// What paid, as a stock inset list draws it, the lines coming in one after another.
    private var ledger: some View {
        let rows: [(String, Int)] = [
            (L10n.text("lab.gems.card"), engraving.cardReward),
            (L10n.text("lab.gems.fails", String(engraving.failsHung)), engraving.failReward),
            (engraving.season.map { L10n.text("lab.gems.season", String($0)) } ?? "", engraving.seasonReward)
        ].filter { $0.1 > 0 }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                HStack {
                    Text(row.0)
                    Spacer()
                    Text("+\(row.1)").font(LabFont.number(15)).foregroundStyle(LabPalette.gauge)
                }
                .padding(.trailing, 16).frame(minHeight: 48)
                .opacity(listed ? 1 : 0).offset(y: listed ? 0 : 10)
                .animation(.easeOut(duration: 0.4).delay(Double(index) * 0.08), value: listed)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.leading, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityIdentifier("lab.gems.ledger")
    }

    /// The next thing to buy and how far the balance has come toward it.
    private func next(_ item: LabShopItem, before: Int, after: Int) -> some View {
        let price = max(1, item.price ?? 1)
        let ready = after >= price
        let fraction = Double(min(price, counted ? after : before)) / Double(price)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("lab.gems.next")).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Text(ready ? L10n.text("lab.gems.ready") : L10n.text("lab.gems.left", String(price - after)))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(ready ? LabPalette.pass : .secondary)
            }
            HStack {
                Text(item.name.text).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Spacer()
                Text("\(min(after, price)) / \(price)").font(LabFont.number(13)).foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(LabPalette.surface(1))
                    Capsule().fill(ready ? LabPalette.pass : LabPalette.gauge).frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 8)
            .animation(.spring(duration: 1.0, bounce: 0.1), value: counted)
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .opacity(listed ? 1 : 0).offset(y: listed ? 0 : 10)
        .animation(.easeOut(duration: 0.4).delay(0.24), value: listed)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lab.gems.next")
    }
}
