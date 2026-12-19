import SwiftUI

// 文字樣式。Mac 維持原本安靜的灰階與細字；手機螢幕小、常在戶外看，
// 所以次要文字深一點、說明字大一級、數字粗一點，而且對比都在 4.5:1 以上（最淡的 .faint 除外）。

extension Color {
    #if os(iOS)
    private static func phone(light: UInt32, dark: UInt32) -> Color {
        func c(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let l = c(light), d = c(dark)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? d : l })
    }
    /// 次要文字：說明、日期、單位
    static let softInk = phone(light: 0x55555B, dark: 0xB8B8BE)
    static let faintInk = phone(light: 0x7A7A80, dark: 0x8E8E93)
    /// 文字用的紅、綠、橘：系統色在白底上太亮，看不清楚
    static let textRed = phone(light: 0xCF222E, dark: 0xFF5F57)
    static let textGreen = phone(light: 0x167A3A, dark: 0x3DD568)
    static let textOrange = phone(light: 0xA85300, dark: 0xFFA62B)
    /// 估算的數字：手機上不變灰，來源由上方的文字標示
    static let estimateInk = Color.primary
    /// 縮排在子分類底下的金額
    static let nestedInk = Color.primary
    #else
    static let softInk = Color.secondary
    static let textRed = Color.red
    static let textGreen = Color.green
    static let textOrange = Color.orange
    static let estimateInk = Color.secondary
    static let nestedInk = Color.secondary
    #endif
}

extension ShapeStyle where Self == AnyShapeStyle {
    /// 次要文字
    static var soft: AnyShapeStyle {
        #if os(iOS)
        AnyShapeStyle(Color.softInk)
        #else
        AnyShapeStyle(.secondary)
        #endif
    }
    /// 最不重要的：箭頭、持平
    static var faint: AnyShapeStyle {
        #if os(iOS)
        AnyShapeStyle(Color.faintInk)
        #else
        AnyShapeStyle(.tertiary)
        #endif
    }
}

extension Font {
    #if os(iOS)
    /// 說明文字（13pt，Mac 是 caption）
    static let note = Font.footnote
    /// 圖表刻度（12pt，Mac 是 caption2）
    static let tick = Font.caption.weight(.medium)
    /// 帳戶名稱與金額，縮排在子分類底下時
    static let nestedName = Font.callout
    static let nestedAmount = Font.callout.weight(.medium)
    #else
    static let note = Font.caption
    static let tick = Font.caption2
    static let nestedName = Font.subheadline
    static let nestedAmount = Font.subheadline
    #endif

    /// 大數字。Mac 用一般粗細；手機加粗，字級可以另外指定
    static func figure(_ size: CGFloat, phone: CGFloat? = nil) -> Font {
        #if os(iOS)
        .system(size: phone ?? size, weight: .semibold)
        #else
        .system(size: size, weight: .regular)
        #endif
    }
}

/// 圖表刻度的文字：手機用深一點、粗一點的字；Mac 維持系統樣式
struct AxisText: View {
    #if os(iOS)
    static let dateCount = 4
    #else
    static let dateCount = 6
    #endif
    private let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        #if os(iOS)
        Text(text).font(.tick).foregroundStyle(Color.softInk)
        #else
        Text(text)
        #endif
    }
}

/// 走勢圖上超過這麼多點就不畫圓點，只留線：手機畫面窄，每天一個點會糊在一起
enum ChartStyle {
    #if os(iOS)
    static let maxDots = 16
    #else
    static let maxDots = Int.max
    #endif
}

extension View {
    /// 手機各頁的標題一律用小的，切換時不會忽大忽小，也多留一點空間給內容
    @ViewBuilder func compactTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// 手機的列表：左右邊距和背景跟總覽的卡片一致
    @ViewBuilder func phoneList() -> some View {
        #if os(iOS)
        self.contentMargins(.horizontal, 16, for: .scrollContent)
            .contentMargins(.top, 12, for: .scrollContent)
            .scrollContentBackground(.hidden)
            .background(Color.groupedBackground)
        #else
        self
        #endif
    }
}
