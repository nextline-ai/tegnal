import SwiftUI

/// The TEGNAL symbol of the app icon (TEG over NAL), drawn from `AppIcon.icon/Assets/symbol.svg` in its 1024-point square.
/// Used for the app icons in the shop and the member badge.
struct TEGNALMark: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 1024
        let origin = CGPoint(x: rect.midX - 512 * scale, y: rect.midY - 512 * scale)
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * scale, y: origin.y + y * scale) }
        var p = Path()
        func m(_ x: CGFloat, _ y: CGFloat) { p.move(to: q(x, y)) }
        func l(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: q(x, y)) }
        func c(_ x: CGFloat, _ y: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            p.addCurve(to: q(x, y), control1: q(x1, y1), control2: q(x2, y2))
        }
        func z() { p.closeSubpath() }
        m(224.27, 291.11); l(394.04, 291.11); l(395.65, 342.13); l(388.47, 342.13)
        c(375.06, 310.83, 384.95, 326.1, 380.48, 315.67); c(340.83, 303.57, 369.64, 305.99, 358.22, 303.57); l(324.12, 303.57); l(324.12, 457.21)
        c(329.54, 478.72, 324.12, 468.78, 325.93, 475.95); c(353.29, 484.19, 333.16, 481.49, 341.07, 483.31); l(353.29, 489.76); l(265.77, 489.76)
        l(265.77, 484.19); c(289.52, 477.92, 278.47, 483.22, 286.39, 481.13); c(294.21, 453.7, 292.65, 474.71, 294.21, 466.64); l(294.21, 303.58)
        l(277.35, 303.58); c(243.41, 310.76, 260.73, 303.58, 249.42, 305.98); c(229.85, 342.13, 237.4, 315.55, 232.88, 326.01); l(222.52, 342.13)
        l(224.28, 291.11); z()
        m(405.18, 484.19); c(426.66, 478.28, 416.22, 483.02, 423.38, 481.06); c(431.57, 457.21, 429.93, 475.51, 431.57, 468.49); l(431.57, 323.65)
        c(426.73, 302.76, 431.57, 313, 429.96, 306.03); c(405.18, 296.68, 423.51, 299.49, 416.32, 297.46); l(405.18, 291.11); l(564.69, 291.11)
        l(565.72, 334.07); l(558.1, 334.07); c(546.67, 308.39, 555.56, 320.84, 551.75, 312.28); c(512.66, 302.55, 541.59, 304.5, 530.25, 302.55)
        l(471.78, 302.55); c(463.62, 304.68, 467.37, 302.55, 464.65, 303.26); c(462.08, 312.67, 462.59, 306.1, 462.08, 308.76); l(462.08, 379.67)
        l(508.41, 379.67); c(532.89, 373.98, 521.21, 379.67, 529.37, 377.78); c(541.39, 350.93, 536.41, 370.18, 539.24, 362.51); l(548.43, 350.93)
        l(548.43, 420.27); l(541.39, 420.27); c(532.74, 397.18, 539.14, 408.64, 536.26, 400.94); c(508.4, 391.54, 529.22, 393.42, 521.11, 391.54)
        l(462.07, 391.54); l(462.07, 465.87); c(467.72, 476.43, 462.07, 471.83, 463.95, 475.35); c(501.57, 478.04, 471.49, 477.51, 482.77, 478.04)
        c(546.64, 471.37, 521.93, 478.04, 536.95, 475.82); c(572.76, 439.04, 556.33, 466.92, 565.04, 456.15); l(581.12, 439.04); l(567.49, 489.77)
        l(405.2, 489.77); l(405.2, 484.2); z()
        m(730.65, 292.43); c(750, 297.27, 741.89, 295.66, 748.34, 297.27); c(759.16, 294.78, 754.3, 297.27, 757.35, 296.44); c(763.78, 287.6, 760.97, 293.12, 762.51, 290.73)
        l(770.38, 287.6); l(772.73, 350.79); l(765.84, 350.79); c(746.78, 318.24, 759.68, 336.23, 753.33, 325.38)
        c(700.6, 299.47, 734.95, 305.73, 719.56, 299.47); c(649.8, 321.39, 681.64, 299.47, 664.41, 306.78); c(627.88, 393.59, 635.19, 336, 627.88, 360.07); c(649.72, 458.39, 627.88, 421.25, 635.16, 442.85)
        c(703.67, 481.7, 664.28, 473.93, 682.27, 481.7); c(716.43, 480.68, 707.29, 481.7, 711.54, 481.36); c(730.36, 477.46, 721.32, 480, 725.96, 478.93); c(743.7, 471.39, 737.49, 475.12, 741.94, 473.1)
        c(746.34, 463.85, 745.46, 469.68, 746.34, 467.17); l(746.34, 416.02); c(741.43, 394.35, 746.34, 404.42, 744.7, 397.2); c(719.95, 389.04, 738.15, 391.5, 731, 389.73)
        l(719.95, 383.47); l(796.48, 383.47); l(796.48, 389.04); c(781.67, 392.71, 789.05, 389.53, 784.11, 390.75)
        c(775.51, 412.06, 777.57, 395.84, 775.51, 402.29); l(775.51, 471.14); c(749.64, 485.21, 775.51, 474.66, 766.88, 479.35); c(699.87, 494.01, 732.39, 491.07, 715.8, 494.01)
        c(625.69, 468.35, 670.55, 494.01, 645.82, 485.46); c(592.41, 392.41, 603.5, 449.49, 592.41, 424.17); c(618.95, 320.57, 592.41, 364.46, 601.26, 340.51); c(696.36, 287.58, 638.4, 298.58, 664.2, 287.58)
        c(730.67, 292.42, 707.99, 287.58, 719.43, 289.19); z()
        m(231.08, 727.59); c(254.27, 719.42, 243.12, 726.36, 250.85, 723.64); c(259.39, 690.07, 257.68, 715.2, 259.39, 705.42); l(259.39, 561.72)
        l(255.41, 557.03); c(244.53, 547.72, 251.14, 552.01, 247.52, 548.91); c(231.09, 545.66, 241.54, 546.53, 237.06, 545.85); l(231.09, 540.25)
        l(280.8, 540.25); l(393.25, 679.63); l(393.25, 582.82); c(386.14, 551.73, 393.25, 566.9, 390.88, 556.53)
        c(365.37, 545.65, 383.01, 548.62, 376.09, 546.6); l(365.37, 540.24); l(433.79, 540.24); l(433.79, 545.65)
        c(411.6, 553.76, 422.7, 546.79, 415.3, 549.49); c(406.05, 583.06, 407.9, 558.03, 406.05, 567.8); l(406.05, 736.4); l(401.07, 736.4)
        l(272.19, 576.66); l(272.19, 690.07); c(279.16, 721.19, 272.19, 705.99, 274.51, 716.36); c(299.5, 727.58, 282.19, 724.32, 288.98, 726.45)
        l(299.5, 732.99); l(231.08, 732.99); l(231.08, 727.58); z()
        m(418.49, 735.99); l(418.49, 730.58); c(435.35, 722.12, 425.98, 729.74, 431.6, 726.92); c(454.61, 682.79, 439.1, 717.33, 445.52, 704.22)
        l(515.3, 539.83); l(521.1, 539.83); l(593.68, 704.98); c(605.27, 725.28, 598.52, 715.92, 602.38, 722.69)
        c(619.85, 730.58, 608.16, 727.87, 613.02, 729.64); l(619.85, 735.99); l(545.77, 735.99); l(545.77, 730.58)
        c(562.23, 727.82, 554.28, 729.82, 559.77, 728.9); c(565.93, 719.82, 564.69, 726.74, 565.93, 724.07); c(564.51, 712.32, 565.93, 718.41, 565.45, 715.91); c(560.53, 700.99, 563.56, 708.73, 562.23, 704.96)
        l(548.87, 672.97); l(472.1, 672.97); c(458.55, 707.86, 464.53, 692.03, 460.02, 703.66); c(456.34, 717.84, 457.08, 712.06, 456.34, 715.39)
        c(462.31, 728.03, 456.34, 722.75, 458.33, 726.15); c(476.22, 730.58, 464.77, 729.16, 469.41, 730.01); l(476.22, 735.99); l(418.49, 735.99)
        z()
        m(543.95, 661.17); l(510.57, 580.94); l(477.03, 661.17); l(543.95, 661.17)
        z()
        m(627.85, 730.5); c(649.01, 724.68, 638.73, 729.35, 645.79, 727.41); c(653.85, 703.92, 652.24, 721.95, 653.85, 715.03); l(653.85, 572.32)
        c(649.08, 551.73, 653.85, 561.82, 652.26, 554.96); c(627.84, 545.73, 645.9, 548.5, 638.82, 546.51); l(627.84, 540.24); l(711.34, 540.24)
        l(711.34, 545.73); c(689.45, 551.08, 700.46, 546.31, 693.16, 548.09); c(683.89, 570.29, 685.74, 554.07, 683.89, 560.47); l(683.89, 712.44)
        c(685.55, 720.17, 683.89, 715.72, 684.44, 718.29); c(692.85, 723.71, 686.66, 722.05, 689.09, 723.23); c(699.87, 724.29, 695.07, 724, 697.41, 724.19); c(713.68, 724.43, 702.33, 724.39, 706.93, 724.43)
        c(767.05, 717.93, 740, 724.43, 757.79, 722.26); c(793.95, 684.7, 776.31, 713.6, 785.27, 702.52); l(801.47, 684.7); l(787.01, 735.98)
        l(627.83, 735.98); l(627.83, 730.49); z()
        return p
    }
}

/// An app icon as the home screen shows it: its fill and the symbol, in the system's rounded square.
struct LabAppIconPreview: View {
    let icon: LabAppIcon?
    var body: some View {
        let colors: (top: String, bottom: String, ink: String) = icon?.colors ?? ("ECEEEE", "FFFFFF", "000000")
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                .fill(LinearGradient(colors: [Color(labHex: colors.top), Color(labHex: colors.bottom)], startPoint: .top, endPoint: .bottom))
                .overlay { TEGNALMark().fill(Color(labHex: colors.ink)) }
                .overlay { RoundedRectangle(cornerRadius: side * 0.225, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.75) }
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Member badge

/// How a tier looks: a dark card lit by its own metal.
enum MemberBadgeStyle {
    static func metal(_ tier: MemberSince.Tier) -> [Color] {
        switch tier {
        case .founder: return [Color(labHex: "FFE29A"), Color(labHex: "E0A21C"), Color(labHex: "8A5A00")]
        case .early: return [Color(labHex: "E6E9F2"), Color(labHex: "9AA3B8"), Color(labHex: "4B5263")]
        case .member: return [Color(labHex: "F0C7A0"), Color(labHex: "B87A4B"), Color(labHex: "5E3A1E")]
        }
    }
    static func ground(_ tier: MemberSince.Tier) -> [Color] {
        switch tier {
        case .founder: return [Color(labHex: "2A2118"), Color(labHex: "0E0E10")]
        case .early: return [Color(labHex: "1D2233"), Color(labHex: "0B0C12")]
        case .member: return [Color(labHex: "27201C"), Color(labHex: "0F0E0E")]
        }
    }
    static func title(_ tier: MemberSince.Tier) -> String { L10n.text("member.tier." + tier.rawValue) }

    static func since(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: L10n.language)
        format.setLocalizedDateFormatFromTemplate("yMMMM")
        return L10n.text("member.since", format.string(from: date))
    }

    /// "Day 52 together" in the first year, "2 years together" after.
    static func tenure(_ date: Date, now: Date = Date()) -> String {
        let years = MemberSince.years(since: date, now: now)
        return years > 0 ? L10n.text("member.years", String(years)) : L10n.text("member.days", String(MemberSince.days(since: date, now: now)))
    }
}

/// The medallion: the symbol struck in the tier's metal inside a ring, with the year mark under it once a year has passed.
struct MemberMedallion: View {
    let tier: MemberSince.Tier
    let years: Int
    var size: CGFloat = 64

    var body: some View {
        let metal = MemberBadgeStyle.metal(tier)
        ZStack {
            Circle().fill(LinearGradient(colors: [metal[0], metal[1], metal[2]], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.85), metal[2]], startPoint: .top, endPoint: .bottom), lineWidth: size * 0.04)
                .padding(size * 0.07)
            TEGNALMark().fill(metal[2].opacity(0.92)).frame(width: size * 0.9, height: size * 0.9)
                .shadow(color: .white.opacity(0.5), radius: 0, y: size * 0.01)
            if years > 0 {
                Text(String(years)).font(.system(size: size * 0.2, weight: .heavy, design: .rounded)).foregroundStyle(metal[2])
                    .frame(width: size * 0.34, height: size * 0.34)
                    .background(Circle().fill(metal[0]))
                    .overlay { Circle().strokeBorder(metal[2].opacity(0.6), lineWidth: 1) }
                    .offset(x: size * 0.36, y: size * 0.36)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: metal[1].opacity(0.45), radius: size * 0.18, y: size * 0.05)
        .accessibilityHidden(true)
    }
}

/// The member card in the lab's 코스 tab, beside who made TEGNAL: since when this person has been with it, and their tier.
/// A tap explains the tiers and how the date was found.
struct MemberBadgeCard: View {
    @State private var badge = MemberBadge.shared
    @State private var showing = false
    @State private var sheen = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let since = badge.since, let tier = badge.tier {
            Button { showing = true } label: {
                HStack(spacing: 16) {
                    MemberMedallion(tier: tier, years: MemberSince.years(since: since.date, now: Date()), size: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MemberBadgeStyle.title(tier).uppercased()).font(.system(size: 11, weight: .heavy)).tracking(1.4)
                            .foregroundStyle(MemberBadgeStyle.metal(tier)[0])
                        Text(MemberBadgeStyle.since(since.date)).font(.system(size: 19, weight: .bold)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(MemberBadgeStyle.tenure(since.date)).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.6))
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(.white.opacity(0.4))
                }
                .padding(18)
                .background {
                    ZStack {
                        LinearGradient(colors: MemberBadgeStyle.ground(tier), startPoint: .topLeading, endPoint: .bottomTrailing)
                        RadialGradient(colors: [MemberBadgeStyle.metal(tier)[1].opacity(0.3), .clear], center: .topLeading, startRadius: 0, endRadius: 240)
                    }
                }
                .overlay { LabSheen(progress: sheen) }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(MemberBadgeStyle.metal(tier)[1].opacity(0.35), lineWidth: 1) }
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(MemberBadgeStyle.title(tier) + ", " + MemberBadgeStyle.since(since.date) + ", " + MemberBadgeStyle.tenure(since.date))
            .accessibilityHint(L10n.text("member.hint"))
            .accessibilityIdentifier("member.badge")
            .appSheet(isPresented: $showing) { MemberBadgeSheet() }
            .task { if !reduceMotion { try? await Task.sleep(for: .milliseconds(400)); withAnimation(.easeInOut(duration: 1.2)) { sheen = 1 } } }
        }
    }
}

/// The badge as a Settings row, beside the developer's section: the medallion, the tier and since when.
struct MemberBadgeRow: View {
    @State private var badge = MemberBadge.shared
    @State private var showing = false

    var body: some View {
        if let since = badge.since, let tier = badge.tier {
            Button { showing = true } label: {
                HStack(spacing: 12) {
                    MemberMedallion(tier: tier, years: MemberSince.years(since: since.date, now: Date()), size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MemberBadgeStyle.title(tier)).font(.body.weight(.semibold)).foregroundStyle(.primary)
                        Text(MemberBadgeStyle.since(since.date) + " · " + MemberBadgeStyle.tenure(since.date)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(L10n.text("member.hint"))
            .accessibilityIdentifier("settings.member")
            .appSheet(isPresented: $showing) { MemberBadgeSheet() }
        }
    }
}

/// What the badge means: the medallion large, the tiers, and how sure the date is.
struct MemberBadgeSheet: View {
    @State private var badge = MemberBadge.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let since = badge.since, let tier = badge.tier {
                    Section {
                        VStack(spacing: 12) {
                            MemberMedallion(tier: tier, years: MemberSince.years(since: since.date, now: Date()), size: 112)
                            Text(MemberBadgeStyle.title(tier)).font(.title2.weight(.bold))
                            Text(MemberBadgeStyle.since(since.date)).font(.headline).foregroundStyle(.secondary)
                            Text(MemberBadgeStyle.tenure(since.date)).font(.subheadline).foregroundStyle(.secondary)
                            Text(L10n.text("member.thanks")).font(.callout).multilineTextAlignment(.center).padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .accessibilityElement(children: .combine)
                    }
                    Section {
                        ForEach(MemberSince.Tier.allCases, id: \.self) { each in
                            HStack(spacing: 12) {
                                MemberMedallion(tier: each, years: 0, size: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(MemberBadgeStyle.title(each)).font(.body.weight(each == tier ? .bold : .regular))
                                    Text(L10n.text("member.tier." + each.rawValue + ".detail")).font(.footnote).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if each == tier { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityLabel(L10n.text("member.yours")) }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    } header: { Text(L10n.text("member.tiers")) } footer: { Text(L10n.text("member.yearMarks")) }
                    Section {
                        Label(L10n.text("member.source." + since.source.rawValue), systemImage: since.source == .appStore ? "checkmark.seal" : "calendar")
                        if let version = since.version, !version.isEmpty {
                            LabeledContent(L10n.text("member.firstBuild"), value: version)
                        }
                    } header: { Text(L10n.text("member.basis")) } footer: { Text(L10n.text("member.basis.footer")) }
                }
            }
            .navigationTitle(L10n.text("member.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Close")) { dismiss() } } }
        }
    }
}
