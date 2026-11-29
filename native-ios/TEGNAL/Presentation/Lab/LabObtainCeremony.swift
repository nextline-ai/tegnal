import SwiftUI

/// What the ceremony is for: buying an item, or bringing an owned item's files onto this device again (free).
struct LabObtainRequest: Identifiable {
    enum Kind { case purchase, download }
    let item: LabShopItem
    let kind: Kind
    var id: String { item.id + (kind == .purchase ? ".buy" : ".get") }
}

/// The full-screen unboxing every shop good goes through when it is bought or downloaded (user, 2026-11-29): a gift box in the
/// item's colour waits under the lab's dark vault light while the work runs, for at least `LabObtain.minimum`; then the lid lifts,
/// the item's art rises out of the box with the shop's gem burst and sheen, and its name and where it is used follow. A failure
/// shakes the box, says what went wrong and that no 보석 were spent, and offers to try again. With Reduce Motion the box stays
/// still, a plain progress indicator runs, and the art fades in.
///
/// `perform` does the real work and throws what went wrong: for a purchase `LabStore.obtain` (files first, gems last), for a
/// download `LabGoods.obtain` inside `LabObtain.run`.
struct LabObtainCeremony: View {
    let request: LabObtainRequest
    let perform: () async throws -> Void
    /// Called when the ceremony closes: true once the item was obtained.
    let finished: (Bool) -> Void

    enum Phase: Equatable { case working, opened, failed(String) }
    @State private var phase = Phase.working
    @State private var attempt = 0
    @State private var bob = false
    @State private var orbit = 0.0
    @State private var risen = false
    @State private var sheen = 0.0
    @State private var shake = 0.0
    @State private var line = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var item: LabShopItem { request.item }
    private var color: Color { LabShopStyle.color(item) }
    private var hex: String { LabShopStyle.hex(item) }

    /// What the waiting line says, one after another while the box waits.
    private var lines: [String] {
        let keys = request.kind == .purchase
            ? ["lab.obtain.wrapping", item.downloads ? "lab.obtain.fetching" : "lab.obtain.checking", "lab.obtain.almost"]
            : ["lab.obtain.fetching", "lab.obtain.checking", "lab.obtain.almost"]
        return keys.map { L10n.text($0) }
    }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                Spacer(minLength: 20)
                stage.frame(height: 300)
                caption.padding(.top, 28).padding(.horizontal, 28)
                Spacer(minLength: 20)
                buttons.padding(.horizontal, 24).padding(.bottom, 12)
            }
        }
        .environment(\.colorScheme, .dark)
        .task(id: attempt) { await run() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lab.obtain")
    }

    // MARK: Pieces

    /// The shop wallet's dark vault, lit from above in the item's colour.
    private var background: some View {
        ZStack {
            LinearGradient(colors: [Color(labHex: "2A2118"), Color(labHex: "0E0E10")], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [color.opacity(phase == .opened ? 0.55 : 0.35), .clear], center: UnitPoint(x: 0.5, y: 0.36), startRadius: 0, endRadius: 360)
                .animation(.easeInOut(duration: 0.8), value: phase)
            RadialGradient(colors: [Color(labHex: "FFB02E").opacity(0.18), .clear], center: .topTrailing, startRadius: 0, endRadius: 320)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private var stage: some View {
        ZStack {
            if phase == .opened {
                // Rays turning slowly behind what came out of the box.
                if !reduceMotion {
                    LabObtainRays(color: color).frame(width: 520, height: 520).opacity(risen ? 0.9 : 0)
                        .animation(.easeOut(duration: 0.7), value: risen)
                }
                LabShopArt(item: item, symbolSize: 58)
                    .frame(width: 230, height: 170)
                    .overlay { LabSheen(progress: sheen) }
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1) }
                    .labCardShadow(color.opacity(0.55), radius: 26, y: 12)
                    .scaleEffect(risen ? 1 : (reduceMotion ? 1 : 0.45))
                    .offset(y: risen || reduceMotion ? 0 : 70)
                    .opacity(risen ? 1 : 0)
                    .transition(.identity)
                if risen, !reduceMotion { LabShopBurst(color: color, seal: false) }
            }
            if phase != .opened || (!risen && !reduceMotion) {
                LabGiftBox(hex: hex, lidOpen: phase == .opened, dimmed: isFailed)
                    .frame(width: 170, height: 170)
                    .offset(y: bob && phase == .working && !reduceMotion ? -8 : 0)
                    .rotationEffect(.degrees(phase == .working && !reduceMotion ? (bob ? 1.5 : -1.5) : 0))
                    .modifier(LabShake(amount: shake))
                    .opacity(phase == .opened && !reduceMotion ? (risen ? 0 : 1) : 1)
                    .transition(.opacity)
            }
            if phase == .working, !reduceMotion { LabOrbitingGems(angle: orbit).frame(width: 280, height: 280).allowsHitTesting(false) }
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private var isFailed: Bool { if case .failed = phase { return true } else { return false } }

    @ViewBuilder private var caption: some View {
        VStack(spacing: 10) {
            switch phase {
            case .working:
                Text(item.name.text).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                Text(lines[min(line, lines.count - 1)]).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                    .contentTransition(.opacity).id(line)
                    .transition(.opacity)
                if reduceMotion { ProgressView().tint(.white).padding(.top, 6) } else { LabObtainProgress().frame(width: 140, height: 4).padding(.top, 10) }
            case .opened:
                Label(L10n.text(request.kind == .purchase ? "lab.obtain.bought" : "lab.obtain.received"), systemImage: "checkmark.seal.fill")
                    .font(.system(size: 14, weight: .heavy)).foregroundStyle(LabPalette.pass)
                    .accessibilityIdentifier("lab.obtain.done")
                Text(item.name.text).font(.system(size: 30, weight: .bold)).foregroundStyle(.white).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let scope = item.goodsScope { LabScopeChip(scope: scope, onDark: true) }
            case .failed(let message):
                Text(L10n.text("lab.obtain.failed")).font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
                Text(message).font(.system(size: 15)).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                if request.kind == .purchase {
                    Label(L10n.text("lab.obtain.notCharged"), systemImage: "diamond").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(labHex: "FFD36B"))
                        .accessibilityIdentifier("lab.obtain.notCharged")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(phase == .opened && !risen ? 0 : 1)
        .animation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(duration: 0.5), value: phase)
        .animation(.easeInOut(duration: 0.35), value: line)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var buttons: some View {
        VStack(spacing: 10) {
            switch phase {
            case .working:
                // Nothing to press while the box is being opened; the space is kept so nothing jumps.
                Color.clear.frame(height: 50)
            case .opened:
                // Glass buttons do not fade well; the button comes in once the art has risen.
                if risen {
                    Button { finished(true) } label: { Text(L10n.text("lab.season.continue")).font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity).frame(minHeight: 30) }
                        .labPrimary().buttonBorderShape(.capsule)
                        .transition(.opacity)
                        .accessibilityIdentifier("lab.obtain.continue")
                } else {
                    Color.clear.frame(height: 50)
                }
            case .failed:
                Button { attempt += 1 } label: { Text(L10n.text("Try Again")).font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity).frame(minHeight: 30) }
                    .labPrimary().buttonBorderShape(.capsule)
                    .accessibilityIdentifier("lab.obtain.retry")
                Button { finished(false) } label: { Text(L10n.text("Close")).font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity).frame(minHeight: 30) }
                    .labSecondary().buttonBorderShape(.capsule)
                    .accessibilityIdentifier("lab.obtain.close")
            }
        }
    }

    // MARK: Running

    private func run() async {
        phase = .working
        risen = false
        line = 0
        if !reduceMotion {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bob = true }
            withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { orbit = 360 }
        }
        let ticker = Task { @MainActor in
            for step in 1..<lines.count {
                try await Task.sleep(for: .milliseconds(1100))
                withAnimation { line = step }
            }
        }
        defer { ticker.cancel() }
        do {
            try await perform()
            ticker.cancel()
            await open()
        } catch is CancellationError {
        } catch {
            LabHaptic.miss()
            let message = (error as? LabObtainError)?.message ?? LabGoods.message(error)
            withAnimation(.snappy) { phase = .failed(message) }
            if !reduceMotion { withAnimation(.linear(duration: 0.5)) { shake += 1 } }
            // The box is drawn, not read: VoiceOver hears how it ended.
            let charged = request.kind == .purchase ? " " + L10n.text("lab.obtain.notCharged") : ""
            AccessibilityNotification.Announcement(L10n.text("lab.obtain.failed") + ". " + message + charged).post()
        }
    }

    private func open() async {
        bob = false
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(duration: 0.55, bounce: 0.35)) { phase = .opened }
        if !reduceMotion { try? await Task.sleep(for: .milliseconds(420)) }
        LabHaptic.pass()
        withAnimation(reduceMotion ? .easeInOut(duration: 0.4) : .spring(duration: 0.7, bounce: 0.32)) { risen = true }
        AccessibilityNotification.Announcement(L10n.text(request.kind == .purchase ? "lab.obtain.bought" : "lab.obtain.received") + ". " + item.name.text).post()
        if !reduceMotion { withAnimation(.easeInOut(duration: 1.0).delay(0.35)) { sheen = 1 } }
    }
}

/// Why a purchase stopped before anything was fetched (`LabStore.BuyResult` other than `.bought`).
struct LabObtainError: Error {
    let result: LabStore.BuyResult
    var message: String {
        switch result {
        case .short(let missing): return L10n.text("lab.shop.shortButton", String(missing))
        case .update: return L10n.text("lab.shop.update")
        default: return L10n.text("lab.shop.failed")
        }
    }
}

// MARK: - Parts

/// A gift box in an item's colour, tied with a gold ribbon: a body, a lid that lifts off, and a bow.
struct LabGiftBox: View {
    let hex: String
    var lidOpen = false
    var dimmed = false

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            let gold = LinearGradient(colors: [Color(labHex: "FFE29A"), Color(labHex: "E0A21C")], startPoint: .top, endPoint: .bottom)
            ZStack {
                // Light from inside once the lid is off.
                Ellipse().fill(RadialGradient(colors: [Color(labHex: "FFE7A8").opacity(lidOpen ? 0.9 : 0), .clear], center: .center, startRadius: 0, endRadius: w * 0.45))
                    .frame(width: w * 0.95, height: h * 0.5).position(x: w / 2, y: h * 0.38)
                // The body.
                RoundedRectangle(cornerRadius: w * 0.08, style: .continuous)
                    .fill(LinearGradient(colors: [LabShopStyle.shade(hex, 0.12), LabShopStyle.shade(hex, -0.35)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(alignment: .center) { Rectangle().fill(gold).frame(width: w * 0.14) }
                    .overlay { RoundedRectangle(cornerRadius: w * 0.08, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 1) }
                    .clipShape(RoundedRectangle(cornerRadius: w * 0.08, style: .continuous))
                    .frame(width: w * 0.78, height: h * 0.56).position(x: w / 2, y: h * 0.68)
                // The lid with its band and bow, lifting away when opened.
                ZStack {
                    RoundedRectangle(cornerRadius: w * 0.06, style: .continuous)
                        .fill(LinearGradient(colors: [LabShopStyle.shade(hex, 0.25), LabShopStyle.shade(hex, -0.1)], startPoint: .top, endPoint: .bottom))
                        .overlay(alignment: .center) { Rectangle().fill(gold).frame(width: w * 0.14) }
                        .clipShape(RoundedRectangle(cornerRadius: w * 0.06, style: .continuous))
                        .frame(width: w * 0.88, height: h * 0.18)
                    LabBow().fill(gold).frame(width: w * 0.42, height: h * 0.2).offset(y: -h * 0.15)
                }
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                .position(x: w / 2, y: h * 0.36)
                .offset(x: lidOpen ? w * 0.18 : 0, y: lidOpen ? -h * 0.7 : 0)
                .rotationEffect(.degrees(lidOpen ? 24 : 0))
                .opacity(lidOpen ? 0 : 1)
            }
            .saturation(dimmed ? 0.1 : 1)
            .opacity(dimmed ? 0.75 : 1)
        }
    }
}

/// A ribbon bow: two loops and their knot.
struct LabBow: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let mid = CGPoint(x: rect.midX, y: rect.maxY * 0.82)
        p.move(to: mid)
        p.addCurve(to: mid, control1: CGPoint(x: rect.minX - rect.width * 0.05, y: rect.minY), control2: CGPoint(x: rect.minX, y: rect.maxY * 1.05))
        p.move(to: mid)
        p.addCurve(to: mid, control1: CGPoint(x: rect.maxX + rect.width * 0.05, y: rect.minY), control2: CGPoint(x: rect.maxX, y: rect.maxY * 1.05))
        p.addEllipse(in: CGRect(x: mid.x - rect.width * 0.09, y: mid.y - rect.height * 0.2, width: rect.width * 0.18, height: rect.height * 0.32))
        return p
    }
}

/// Small gems circling the box while it waits.
struct LabOrbitingGems: View {
    var angle: Double
    var body: some View {
        GeometryReader { proxy in
            let r = min(proxy.size.width, proxy.size.height) / 2
            ForEach(0..<6, id: \.self) { index in
                let a = (angle + Double(index) * 60) * .pi / 180
                Image(systemName: "diamond.fill").font(.system(size: index.isMultiple(of: 2) ? 11 : 8, weight: .bold))
                    .foregroundStyle(index.isMultiple(of: 3) ? Color(labHex: "FFD36B") : .white.opacity(0.75))
                    .position(x: r + cos(a) * r * 0.92, y: r + sin(a) * r * 0.42 + 20)
                    .opacity(0.35 + 0.65 * (sin(a) + 1) / 2)
            }
        }
    }
}

/// Soft rays turning behind what came out of the box.
struct LabObtainRays: View {
    let color: Color
    @State private var turn = 0.0
    var body: some View {
        AngularGradient(colors: Array(repeating: [color.opacity(0.35), .clear, .white.opacity(0.12), .clear], count: 4).flatMap { $0 }, center: .center)
            .mask(RadialGradient(colors: [.white, .clear], center: .center, startRadius: 30, endRadius: 250))
            .rotationEffect(.degrees(turn))
            .onAppear { if !UIAccessibility.isReduceMotionEnabled { withAnimation(.linear(duration: 24).repeatForever(autoreverses: false)) { turn = 360 } } }
            .allowsHitTesting(false)
    }
}

/// A thin bar with a light running along it: something is happening, with no promise of how long.
struct LabObtainProgress: View {
    @State private var run = false
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule().fill(LinearGradient(colors: [.clear, Color(labHex: "FFD36B"), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: proxy.size.width * 0.45)
                    .offset(x: run ? proxy.size.width : -proxy.size.width * 0.45)
            }
            .clipShape(Capsule())
        }
        .onAppear { if !UIAccessibility.isReduceMotionEnabled { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { run = true } } }
    }
}

/// A side-to-side shake, once per whole step of `amount`.
struct LabShake: GeometryEffect {
    var amount: Double
    var animatableData: Double { get { amount } set { amount = newValue } }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(amount * .pi * 6), y: 0))
    }
}

/// Where a good or add-on is used, as a small chip: "Image Mode".
struct LabScopeChip: View {
    let scope: LabGoodsScope
    var onDark = false
    var compact = false
    var body: some View {
        Label(scope.title, systemImage: scope.symbol)
            .font(.system(size: compact ? 10 : 12, weight: .bold))
            .lineLimit(1)
            .foregroundStyle(onDark ? .white : .secondary)
            .padding(.horizontal, compact ? 7 : 10).padding(.vertical, compact ? 4 : 6)
            .background(onDark ? AnyShapeStyle(Color.black.opacity(0.38)) : AnyShapeStyle(LabPalette.surface(1)), in: Capsule())
            .fixedSize()
            .accessibilityLabel(scope.note)
            .accessibilityIdentifier("lab.scope." + scope.rawValue)
    }
}
