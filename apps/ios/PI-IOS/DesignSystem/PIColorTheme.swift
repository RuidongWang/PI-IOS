import SwiftUI
import UIKit
import Observation

/// 页面配色方案（可配置）。契约见 `apps/ios/design/color-palettes.json`。
///
/// quiet-v2 §2 规定「颜色只表达两件事」，但**没有**规定页面底色必须是什么色相。
/// 这里把整套页面色调做成可切换的方案：用户选「暖纸」时，整个 App 的底色、
/// 卡片、描边、文本层次一起换，而不是逐个 token 手动调。
///
/// 每套方案都必须满足同一套对比度契约（文字 ≥ 4.5:1、非文字 ≥ 3:1），
/// 由 `apps/ios/design/prototype/tools/check_colors.py` 逐套校验。
enum PIColorTheme: String, CaseIterable, Identifiable, Sendable {
    /// 冷灰蓝：默认方案。
    case cool
    /// 暖纸：去蓝调，暖米灰底。
    case warm
    /// 靛雾：蓝调更浓。
    case indigo
    /// 石墨青：低饱和青。
    case slate

    static let storageKey = "pi.colorTheme"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cool: return "冷灰蓝"
        case .warm: return "暖纸"
        case .indigo: return "靛雾"
        case .slate: return "石墨青"
        }
    }

    /// 一句话说明这套方案的调子（不解释实现，只说差别）。
    var subtitle: String {
        switch self {
        case .cool: return "默认"
        case .warm: return "去蓝调"
        case .indigo: return "蓝调更浓"
        case .slate: return "低饱和青"
        }
    }
}

/// 一个明暗模式下的全部 token 值。
struct PIColorTokenSet: Sendable, Equatable {
    var page: UInt32 = 0
    var surface: UInt32 = 0
    var surface2: UInt32 = 0
    var surface3: UInt32 = 0
    var separator: UInt32 = 0
    var separatorStrong: UInt32 = 0
    var text: UInt32 = 0
    var text2: UInt32 = 0
    var text3: UInt32 = 0
    var accent: UInt32 = 0
    var onAccent: UInt32 = 0
    var accentSoft: UInt32 = 0
    var danger: UInt32 = 0
    var dangerSoft: UInt32 = 0
    var warning: UInt32 = 0
    var warningSoft: UInt32 = 0
    var success: UInt32 = 0
    var successSoft: UInt32 = 0
}

/// 全部方案的字面值。
///
/// 格式刻意扁平（一行 = 一个方案 × 一个明暗模式），`check_colors.py` 按行解析，
/// 这样 Swift / JSON / CSS 三边的色值不可能各写各的。
enum PIColorThemeValues {
    static let rows: [String] = [
        "theme=cool mode=light page=#F4F6F9 surface=#FFFFFF surface2=#EDF1F5 surface3=#E3E9F0 separator=#D9E0E8 separatorStrong=#748295 text=#18202B text2=#4B5667 text3=#5C6875 accent=#315FD5 onAccent=#FFFFFF accentSoft=#E8EEFC danger=#A92835 dangerSoft=#FCECEF warning=#754500 warningSoft=#FAF0DC success=#146344 successSoft=#E7F3ED",
        "theme=cool mode=dark page=#0F141B surface=#171E27 surface2=#202936 surface3=#2B3542 separator=#303B49 separatorStrong=#899AAF text=#F0F3F7 text2=#B4BECB text3=#96A3B4 accent=#9DB8FF onAccent=#101623 accentSoft=#223454 danger=#FF918B dangerSoft=#3B2329 warning=#E7B96A warningSoft=#382E1E success=#72C9A5 successSoft=#1D352D",
        "theme=warm mode=light page=#F7F4EE surface=#FFFFFF surface2=#F3EEE5 surface3=#E9E3D7 separator=#E5DED0 separatorStrong=#8B8070 text=#1E1A13 text2=#4E4739 text3=#6A6151 accent=#A64823 onAccent=#FFFFFF accentSoft=#F9EAE2 danger=#A92835 dangerSoft=#FBEDEC warning=#754500 warningSoft=#F8EEDC success=#146344 successSoft=#E7F3ED",
        "theme=warm mode=dark page=#121110 surface=#1A1917 surface2=#232120 surface3=#2C2A27 separator=#383430 separatorStrong=#9C9488 text=#F4F1EB text2=#BDB7AD text3=#9D9689 accent=#ECAD7A onAccent=#221306 accentSoft=#332419 danger=#FF918B dangerSoft=#3B2329 warning=#E7B96A warningSoft=#382E1E success=#72C9A5 successSoft=#1D352D",
        "theme=indigo mode=light page=#EFF0F7 surface=#FFFFFF surface2=#E7E9F4 surface3=#DBDDEE separator=#DEE1EF separatorStrong=#5F6B96 text=#14172B text2=#454B69 text3=#5D6280 accent=#3E4BA8 onAccent=#FFFFFF accentSoft=#E5E8F7 danger=#A92835 dangerSoft=#FBEDEF warning=#6B4400 warningSoft=#F7EDDB success=#12603F successSoft=#E3F1EA",
        "theme=indigo mode=dark page=#0C0F1C surface=#141828 surface2=#1D2233 surface3=#262C3F separator=#2E3448 separatorStrong=#8A93B0 text=#EDF0F9 text2=#B3B9CE text3=#9299B0 accent=#A9B0F5 onAccent=#0F1128 accentSoft=#1C2140 danger=#FF918B dangerSoft=#3B2329 warning=#E7B96A warningSoft=#382E1E success=#72C9A5 successSoft=#1D352D",
        "theme=slate mode=light page=#EFF4F5 surface=#FFFFFF surface2=#E7EDEF surface3=#DBE4E6 separator=#DCE5E7 separatorStrong=#5E7379 text=#111A1C text2=#3C4E53 text3=#5A6E74 accent=#1F6E7E onAccent=#FFFFFF accentSoft=#E2EFF1 danger=#A32D38 dangerSoft=#FBEBED warning=#6B4A00 warningSoft=#F5EEDC success=#146048 successSoft=#E4F1EA",
        "theme=slate mode=dark page=#0C1113 surface=#131A1C surface2=#1C2528 surface3=#263134 separator=#2F3B3E separatorStrong=#8A9CA1 text=#ECF2F3 text2=#B1C0C4 text3=#92A1A5 accent=#86CEDA onAccent=#04232A accentSoft=#16333B danger=#FF918B dangerSoft=#3B2329 warning=#E7B96A warningSoft=#382E1E success=#72C9A5 successSoft=#1D352D",
    ]

    /// 解析后的表：方案 → (浅色, 深色)。
    static let parsed: [PIColorTheme: (light: PIColorTokenSet, dark: PIColorTokenSet)] = {
        var light: [PIColorTheme: PIColorTokenSet] = [:]
        var dark: [PIColorTheme: PIColorTokenSet] = [:]
        for row in rows {
            var fields: [String: String] = [:]
            for pair in row.split(separator: " ") {
                guard let index = pair.firstIndex(of: "=") else { continue }
                fields[String(pair[pair.startIndex..<index])] = String(pair[pair.index(after: index)...])
            }
            guard let themeRaw = fields["theme"],
                  let theme = PIColorTheme(rawValue: themeRaw),
                  let mode = fields["mode"] else { continue }
            if mode == "light" {
                light[theme] = tokenSet(from: fields)
            } else {
                dark[theme] = tokenSet(from: fields)
            }
        }
        var result: [PIColorTheme: (light: PIColorTokenSet, dark: PIColorTokenSet)] = [:]
        for theme in PIColorTheme.allCases {
            guard let l = light[theme], let d = dark[theme] else { continue }
            result[theme] = (light: l, dark: d)
        }
        return result
    }()

    private static func tokenSet(from fields: [String: String]) -> PIColorTokenSet {
        func value(_ key: String) -> UInt32 {
            // 表里的值带 `#` 前缀（与 CSS / JSON 一致），解析前先去掉。
            guard let hex = fields[key]?.trimmingCharacters(in: CharacterSet(charactersIn: "#")),
                  hex.count == 6,
                  let value = UInt32(hex, radix: 16) else { return 0 }
            return value
        }
        return PIColorTokenSet(
            page: value("page"),
            surface: value("surface"),
            surface2: value("surface2"),
            surface3: value("surface3"),
            separator: value("separator"),
            separatorStrong: value("separatorStrong"),
            text: value("text"),
            text2: value("text2"),
            text3: value("text3"),
            accent: value("accent"),
            onAccent: value("onAccent"),
            accentSoft: value("accentSoft"),
            danger: value("danger"),
            dangerSoft: value("dangerSoft"),
            warning: value("warning"),
            warningSoft: value("warningSoft"),
            success: value("success"),
            successSoft: value("successSoft")
        )
    }
}

/// 当前生效的配色方案。
///
/// 选中的方案决定 `PIColor` 里每个 token 实际取什么值。方案切换后所有读
/// `PIColor.*` 的视图会重绘——`@Observable` 的依赖是在 body 求值期间建立的，
/// `PIColor.page` 这类计算属性读取 `current` 时同样会被记录。
@Observable
final class PIColorThemeStore: @unchecked Sendable {
    static let shared = PIColorThemeStore()

    /// 当前方案。写入即持久化。
    var current: PIColorTheme {
        didSet {
            guard current != oldValue else { return }
            defaults.set(current.rawValue, forKey: PIColorTheme.storageKey)
        }
    }

    /// 按方案和色值路径缓存动态 UIColor。SwiftUI 布局时会按需填充缓存，
    /// 只有切换 `current` 才应触发视图刷新。
    @ObservationIgnored private let cacheLock = NSLock()
    @ObservationIgnored private var cache: [PIColorTheme: [ObjectIdentifier: UIColor]] = [:]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
#if DEBUG
        // 夹具可以指定配色方案，让截图与 UI 用例从**已知**的方案出发。
        //
        // 没有它，主题会被上一次运行持久化：上一轮切到暖纸，下一轮的
        // 「切换前」就已经是暖纸，「切换后不变」——用例看不出是切换没生效，
        // 还是切换生效了但取样点不敏感。
        if let raw = ProcessInfo.processInfo.environment["PI_IOS_UI_FIXTURE_COLOR_THEME"],
           let theme = PIColorTheme(rawValue: raw) {
            self.current = theme
            defaults.set(theme.rawValue, forKey: PIColorTheme.storageKey)
            return
        }
#endif
        let raw = defaults.string(forKey: PIColorTheme.storageKey)
        self.current = PIColorTheme(rawValue: raw ?? "") ?? .cool
    }

    /// 指定方案、指定明暗下的某个 token 颜色（配色方案预览用）。
    func previewColor(
        _ keyPath: KeyPath<PIColorTokenSet, UInt32>,
        theme: PIColorTheme,
        scheme: ColorScheme
    ) -> Color {
        guard let values = PIColorThemeValues.parsed[theme] else { return .clear }
        let set = scheme == .dark ? values.dark : values.light
        return Color(uiColor: UIColor(rgb: set[keyPath: keyPath]))
    }

    /// 取当前方案下某个 token 的颜色。
    ///
    /// `lightHighContrast` / `darkHighContrast` 只对默认方案生效——其余方案的色值
    /// 本来就更浅/更深，套用默认方案的高对比值会破坏它们各自调好的对比度。
    func color(
        _ keyPath: KeyPath<PIColorTokenSet, UInt32>,
        lightHighContrast: UInt32? = nil,
        darkHighContrast: UInt32? = nil
    ) -> Color {
        Color(uiColor: uiColor(keyPath, lightHighContrast: lightHighContrast, darkHighContrast: darkHighContrast))
    }

    private func uiColor(
        _ keyPath: KeyPath<PIColorTokenSet, UInt32>,
        lightHighContrast: UInt32?,
        darkHighContrast: UInt32?
    ) -> UIColor {
        let theme = current
        // 高对比覆盖只属于默认方案。
        let appliesOverride = theme == .cool
        let lightOverride = appliesOverride ? lightHighContrast : nil
        let darkOverride = appliesOverride ? darkHighContrast : nil
        let cacheKey = ObjectIdentifier(keyPath)
        if let cached = cacheLock.withLock({ cache[theme]?[cacheKey] }) { return cached }
        guard let values = PIColorThemeValues.parsed[theme] else { return .clear }
        let light = UIColor(rgb: values.light[keyPath: keyPath])
        let dark = UIColor(rgb: values.dark[keyPath: keyPath])
        let resolved = UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHighContrast = traits.accessibilityContrast == .high
            if isHighContrast {
                if isDark, let darkOverride { return UIColor(rgb: darkOverride) }
                if !isDark, let lightOverride { return UIColor(rgb: lightOverride) }
            }
            return isDark ? dark : light
        }
        cacheLock.withLock { cache[theme, default: [:]][cacheKey] = resolved }
        return resolved
    }
}
