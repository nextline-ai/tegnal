import Foundation
import Observation
import UIKit

/// App icons the shop sells (user, 2026-11-29). The artwork is in the app: each is an Icon Composer document beside
/// `AppIcon.icon` (`AppIcon-Midnight.icon` …, listed in the target's Alternate App Icon Sets) and an activity alias on Android.
/// These first three are stand-ins derived from the default icon (`native-ios/scripts/make_alternate_icons.py`): the same
/// symbol on another fill, to be replaced with drawn artwork under the same names.
///
/// Bought with 보석 like any permanent good (`icon.<name>`, the purchase travels in `lab_records`); once owned it can be chosen,
/// and the default icon can always be chosen again for free. Which icon is shown is this device's own setting.
enum LabAppIcon: String, CaseIterable, Sendable {
    case midnight, gold, violet

    /// The shop item that sells it.
    var item: String { "icon." + rawValue }
    /// The alternate icon set's name in the app bundle.
    var alternateName: String { "AppIcon-" + rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Price in 보석. Three icons at 100 keep what lasts at 69% of every course's payout (C3 in `docs/features/gem-economy.md`:
    /// 3,100 + 300 = 3,400 of 4,910), below the add-on rung of the ladder since an icon only changes how the app looks.
    static let price = 100

    /// The fill from top to bottom and the symbol's colour, as six hexadecimal digits. The same as the artwork's.
    var colors: (top: String, bottom: String, ink: String) {
        switch self {
        case .midnight: return ("2A2F3D", "07080C", "FFFFFF")
        case .gold: return ("FFD36B", "E08A00", "2A1A06")
        case .violet: return ("9A84FF", "5B3FD9", "FFFFFF")
        }
    }

    /// The shop card's colour: the icon's own, light enough to read as the card's kind line on a dark card.
    var cardColor: String {
        switch self {
        case .midnight: return "5A6584"
        case .gold: return "E08A00"
        case .violet: return "6B4EFF"
        }
    }

    var name: LabText {
        switch self {
        case .midnight: return LabText(values: ["ko": "미드나이트 아이콘", "en": "Midnight Icon", "ja": "ミッドナイトアイコン"])
        case .gold: return LabText(values: ["ko": "골드 아이콘", "en": "Gold Icon", "ja": "ゴールドアイコン"])
        case .violet: return LabText(values: ["ko": "바이올렛 아이콘", "en": "Violet Icon", "ja": "バイオレットアイコン"])
        }
    }

    private var summary: LabText {
        switch self {
        case .midnight: return LabText(values: ["ko": "밤하늘처럼 어두운 홈 화면 아이콘", "en": "A home screen icon as dark as the night sky", "ja": "夜空のように暗いホーム画面アイコン"])
        case .gold: return LabText(values: ["ko": "보석처럼 빛나는 금빛 아이콘", "en": "A golden icon that shines like a gem", "ja": "ジェムのように輝く金色のアイコン"])
        case .violet: return LabText(values: ["ko": "2D AI 배우기의 보랏빛 아이콘", "en": "An icon in Learn 2D AI's violet", "ja": "「2D AIを学ぶ」の紫のアイコン"])
        }
    }

    static let sectionTitle = LabText(values: ["ko": "앱 아이콘", "en": "App Icons", "ja": "アプリアイコン"])

    private static let detail = LabText(values: [
        "ko": "홈 화면의 TEGNAL 아이콘을 바꿉니다.\n\n- 한 번 사면 계속 가지며, 다른 기기에서도 산 것으로 보입니다\n- 언제든 기본 아이콘으로 무료로 되돌릴 수 있습니다\n- 아이콘을 바꾸면 시스템이 알림을 한 번 보여 줍니다",
        "en": "Changes the TEGNAL icon on your home screen.\n\n- Yours for good once bought, on your other devices too\n- Switch back to the default icon at any time, for free\n- The system shows a notice once when the icon changes",
        "ja": "ホーム画面のTEGNALアイコンを変えます。\n\n- 一度買えばずっと使え、ほかの端末でも購入済みになります\n- いつでも無料でデフォルトのアイコンに戻せます\n- アイコンを変えるとシステムが一度お知らせを表示します",
    ])

    /// The item the app sells offline and adds to a list that does not carry it (`LabShop.withAppIcons`).
    var shopItem: LabShopItem {
        LabShopItem(id: item, kind: "icon", name: name, summary: summary, symbol: "app.badge", price: Self.price, color: cardColor,
                    detail: Self.detail, icon: rawValue, scope: LabGoodsScope.app.rawValue)
    }
}

/// The icon on this device's home screen: the default, or one of the icons bought in the shop.
@MainActor @Observable
final class AppIcons {
    static let shared = AppIcons()

    /// The icon shown now; nil for the default.
    private(set) var current: LabAppIcon?
    private(set) var changing = false

    init() {
        current = UIApplication.shared.alternateIconName.flatMap { name in LabAppIcon.allCases.first { $0.alternateName == name } }
    }

    /// False where the system cannot change the icon.
    var supported: Bool { UIApplication.shared.supportsAlternateIcons }

    /// Why the last change did not happen, to show under the button.
    private(set) var failure: String?

    /// Shows an icon, or the default for nil. Only an owned icon is shown; the default needs nothing.
    func choose(_ icon: LabAppIcon?, owns: ((String) -> Bool)? = nil) async {
        if let icon, !(owns ?? LabStore.shared.owns)(icon.item) { return }
        guard supported, icon != current, !changing else { return }
        changing = true
        failure = nil
        defer { changing = false }
        do {
            try await UIApplication.shared.setAlternateIconName(icon?.alternateName)
            current = icon
        } catch {
            failure = error.localizedDescription
            NSLog("TEGNAL app icon change failed: %@", String(describing: error))
        }
    }
}
