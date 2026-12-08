import SwiftUI

/// Settings in two columns on a wide window, as the system Settings app on iPad: the list stays on the left and the
/// page it opens shows on the right, with its own pushes (docs/plans/large-screen.md, phase 4).
/// A compact or medium window keeps the single stack every iPhone has.
@MainActor @Observable final class SettingsSplit {
    enum Page: Hashable {
        case category(SettingsCategory)
        /// A row of a mode's own (Website Connection, Servers…), by its accessibility identifier.
        case custom(String)
    }
    private(set) var page: Page?
    @ObservationIgnored private(set) var customView: AnyView?

    func show(_ category: SettingsCategory) { customView = nil; page = .category(category) }
    func show(_ id: String, _ view: AnyView) { customView = view; page = .custom(id) }
    func isShowing(_ page: Page) -> Bool { self.page == page }
}

private struct SettingsSplitKey: EnvironmentKey {
    static let defaultValue: SettingsSplit? = nil
}

private struct SettingsPageRootKey: EnvironmentKey {
    static let defaultValue = false
}

private struct ModeSwitchInBarKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Set in the list column of a split Settings: its rows open their page beside the list instead of pushing.
    var settingsSplit: SettingsSplit? {
        get { self[SettingsSplitKey.self] }
        set { self[SettingsSplitKey.self] = newValue }
    }
    /// True for the page a split Settings shows beside its list, and for nothing inside it.
    var settingsPageRoot: Bool {
        get { self[SettingsPageRootKey.self] }
        set { self[SettingsPageRootKey.self] = newValue }
    }
    /// False where the mode switch is drawn over the whole window instead of in this column's bar.
    var showsModeSwitchInBar: Bool {
        get { self[ModeSwitchInBarKey.self] }
        set { self[ModeSwitchInBarKey.self] = newValue }
    }
}

/// The mode switch as a bar's centre item, unless the screen draws it elsewhere.
struct BarModeSwitch: View {
    @Environment(\.showsModeSwitchInBar) private var shows
    var body: some View {
        if shows { AppModeSwitch() }
    }
}

/// Stands where each mode's Settings tab had its `NavigationStack`.
struct SettingsSplitHost<Home: View>: View {
    var booru = false
    var video = false
    @ViewBuilder var home: () -> Home
    @Environment(\.layoutClass) private var layoutClass
    @State private var split = SettingsSplit()

    /// The list column: as wide as the largest iPhone's Settings, a little more on a wide window.
    static func listWidth(_ layoutClass: LayoutClass) -> CGFloat { layoutClass == .wide ? 400 : 360 }

    var body: some View {
        if layoutClass.splits {
            HStack(spacing: 0) {
                NavigationStack { home() }
                    .environment(\.settingsSplit, split)
                    .environment(\.showsModeSwitchInBar, false)
                    .frame(width: Self.listWidth(layoutClass))
                Divider().ignoresSafeArea()
                NavigationStack { detail.environment(\.settingsPageRoot, true) }
                    // A new page starts its own pushes over.
                    .id(split.page)
                    // The page keeps a reading width on a wide window, its large title lined up with its rows.
                    .frame(maxWidth: Self.pageWidth)
                    .frame(maxWidth: .infinity)
            }
            // Where it is on every other tab: the middle of the window, in the bar's row.
            .overlay(alignment: .top) {
                AppModeSwitch().frame(height: Self.barHeight)
            }
        } else {
            NavigationStack { home() }
        }
    }

    /// The page column's widest: a reading width of rows and the list's own margins on each side.
    static var pageWidth: CGFloat { ReadableWidth.text.rawValue + 40 }

    /// The navigation bar's row the switch is centred in.
    static var barHeight: CGFloat { 50 }

    @ViewBuilder private var detail: some View {
        switch split.page {
        case .custom?:
            split.customView ?? AnyView(EmptyView())
        case .category(let category)?:
            SettingsCategoryPage(category: category, booru: booru, video: video)
        case nil:
            if let first = SettingsCategory.groups(video: video).first?.first {
                SettingsCategoryPage(category: first, booru: booru, video: video)
                    .onAppear { if split.page == nil { split.show(first) } }
            }
        }
    }
}

/// A Settings row that opens a page: pushed in a single stack, shown beside the list in a split one.
struct SettingsPageLink<Label: View, Destination: View>: View {
    let id: String
    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var label: () -> Label
    @Environment(\.settingsSplit) private var split

    var body: some View {
        if let split {
            Button { split.show(id, AnyView(destination())) } label: { label() }
                .settingsSplitRow(selected: split.isShowing(.custom(id)))
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }
}

/// A link to one of Settings' pages, by its category.
struct SettingsCategoryLink<Label: View>: View {
    let category: SettingsCategory
    /// A row of the list, marked while its page shows; otherwise a button inside a row.
    var row = true
    @ViewBuilder var label: () -> Label
    @Environment(\.settingsSplit) private var split

    var body: some View {
        if let split {
            if row {
                Button { split.show(category) } label: { label() }
                    .settingsSplitRow(selected: split.isShowing(.category(category)))
            } else {
                Button { split.show(category) } label: { label() }
            }
        } else {
            NavigationLink(value: category, label: label)
        }
    }
}

extension View {
    /// The list column's row: filled in the accent colour while its page shows, as the system Settings marks it.
    func settingsSplitRow(selected: Bool) -> some View {
        self
            .buttonStyle(.plain)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .listRowBackground(selected ? Color.accentColor : Color(uiColor: .secondarySystemGroupedBackground))
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// A Settings page's title: a large title above its rows when it shows beside the list (its bar's middle is the
/// mode switch's), inline as before when pushed.
private struct SettingsTitleMode: ViewModifier {
    @Environment(\.settingsPageRoot) private var root
    func body(content: Content) -> some View {
        content
            .environment(\.settingsPageRoot, false)
            .navigationBarTitleDisplayMode(root ? .large : .inline)
    }
}

extension View {
    func settingsTitleMode() -> some View { modifier(SettingsTitleMode()) }
}
