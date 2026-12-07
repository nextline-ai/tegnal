import SwiftUI

/// How much room a window gives, by its width. Screens split, rather than stretch, as the class grows
/// (docs/plans/large-screen.md): compact is every iPhone and keeps today's layouts exactly.
///
/// It is the window's width, not the device's: an iPad in Split View or Stage Manager, or the app in a
/// Mac window, moves between classes while it runs. Ask the idiom only for facts about the hardware.
///
/// It is the window's class: a sheet or popover is narrower than its window, so a screen that may show in
/// one (work information, for one) decides by its own measured width instead.
enum LayoutClass: Int, Comparable, CaseIterable, Sendable {
    /// Under 600 pt: iPhones, iPhone Duo closed or upright, an iPad's narrow Split View pane.
    case compact
    /// 600–899 pt: iPad mini upright, half of an iPad in Split View, iPhone Duo on its side.
    case medium
    /// 900–1279 pt: an 11" or 13" iPad either way up, a small Mac window. Two columns.
    case regular
    /// 1280 pt and over: a 13" iPad on its side, a large Mac window. Two columns and a side panel.
    case wide

    static func of(width: CGFloat) -> LayoutClass {
        switch width {
        case ..<600: .compact
        case ..<900: .medium
        case ..<1280: .regular
        default: .wide
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Room for a second column beside the content.
    var splits: Bool { self >= .regular }
}

/// The widths a column of content may grow to, in place of a different number on every screen.
/// Each is at least the widest iPhone (440 pt), so no iPhone layout changes.
enum ReadableWidth: CGFloat, CaseIterable, Sendable {
    /// A notice, a tip, an empty or error state: a few lines that read as one block.
    case notice = 440
    /// A form, a sheet's content, onboarding, a bar that should read as a control, not a banner.
    case form = 560
    /// Running text and lists: chat, settings pages, dashboards, lesson content.
    case text = 720
    /// Rich panels mixing pictures and text: video details, reports.
    case media = 960
}

private struct LayoutClassKey: EnvironmentKey {
    static let defaultValue: LayoutClass = .compact
}

extension EnvironmentValues {
    /// The window's layout class, set once at the root by `measuresLayoutClass()`.
    var layoutClass: LayoutClass {
        get { self[LayoutClassKey.self] }
        set { self[LayoutClassKey.self] = newValue }
    }
}

private struct LayoutClassReader: ViewModifier {
    @State private var layoutClass: LayoutClass = .of(width: ReaderLayout.windowSize.width)

    func body(content: Content) -> some View {
        content
            .environment(\.layoutClass, layoutClass)
            // Only a change of class reaches the views below, not every point of a window resize.
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { update(proxy.size.width) }
                        .onChange(of: proxy.size.width) { _, width in update(width) }
                }
                .ignoresSafeArea()
            }
    }

    private func update(_ width: CGFloat) {
        let measured = LayoutClass.of(width: width)
        if measured != layoutClass { layoutClass = measured }
    }
}

extension View {
    /// Measures the window and hands its `LayoutClass` to everything inside. Put it once, at the root.
    func measuresLayoutClass() -> some View { modifier(LayoutClassReader()) }

    /// Keeps a column no wider than `width`, centred (or placed by `alignment`) in the room it is given.
    func readableWidth(_ width: ReadableWidth, alignment: Alignment = .center) -> some View {
        frame(maxWidth: width.rawValue, alignment: alignment).frame(maxWidth: .infinity)
    }
}
