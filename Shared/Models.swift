import Foundation
import SwiftUI

enum WidgetKindID {
    static let transparent = "com.wgj.widgetbox.transparent"
    static let glass = "com.wgj.widgetbox.glass"
    static let color = "com.wgj.widgetbox.color"
    static let all = [transparent, glass, color]
}

enum BackgroundMode: String, Codable, CaseIterable, Identifiable {
    case transparent = "真透明"
    case glass = "玻璃模糊"
    case color = "彩色背景"
    var id: String { rawValue }
    var kind: String {
        switch self {
        case .transparent: return WidgetKindID.transparent
        case .glass: return WidgetKindID.glass
        case .color: return WidgetKindID.color
        }
    }
}


/// Layout style of a saved set. The three home-screen widget kinds stay
/// transparent / glass / color; the style travels inside the saved set,
/// so long-pressing a widget and picking a set also picks its style.
enum WidgetStyleKind: String, Codable, CaseIterable, Identifiable {
    case grid = "4×4 图标"
    case orbit = "轨道照片环"
    case clock = "钟表盘"
    case dotRing = "彩点环"
    var id: String { rawValue }

    /// How many app slots this style uses (storage always keeps 16).
    var slotCount: Int {
        switch self {
        case .grid, .orbit: return 16
        case .clock: return 12
        case .dotRing: return 5
        }
    }

    var isWide: Bool { false }
    var hasCenterImage: Bool { self == .orbit || self == .clock || self == .dotRing }

    var systemImage: String {
        switch self {
        case .grid: return "square.grid.4x3.fill"
        case .orbit: return "circle.dotted.circle"
        case .clock: return "clock"
        case .dotRing: return "circle.hexagongrid"
        }
    }
}

enum IconShapeKind: String, Codable, CaseIterable, Identifiable {
    case none = "无形状"
    case rounded = "方形"
    case circle = "圆形"
    case heart = "爱心"
    case flower = "花瓣"
    case clover = "四叶草"
    case blob = "波浪"
    case squircle = "圆角方"
    var id: String { rawValue }
}

struct SlotItem: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var bundleID: String = ""
    var name: String = ""
    /// PNG data (resized) so the widget needs no extra file access.
    var iconData: Data?
    var urlScheme: String = ""
    var isCustom: Bool = false
    /// true when the user uploaded this slot's icon image by hand;
    /// catalog refresh must not overwrite it.
    var customIcon: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, bundleID, name, iconData, urlScheme, isCustom, customIcon
    }

    init(id: String = UUID().uuidString, bundleID: String = "", name: String = "",
         iconData: Data? = nil, urlScheme: String = "", isCustom: Bool = false,
         customIcon: Bool = false) {
        self.id = id
        self.bundleID = bundleID
        self.name = name
        self.iconData = iconData
        self.urlScheme = urlScheme
        self.isCustom = isCustom
        self.customIcon = customIcon
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        iconData = try c.decodeIfPresent(Data.self, forKey: .iconData)
        urlScheme = try c.decodeIfPresent(String.self, forKey: .urlScheme) ?? ""
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
        customIcon = try c.decodeIfPresent(Bool.self, forKey: .customIcon) ?? false
    }
}

struct WidgetSetConfig: Codable, Identifiable, Hashable {
    var id: String = UUID().uuidString
    var name: String = "我的组件"
    /// Always 16 entries; nil = empty slot.
    var slots: [SlotItem?] = Array(repeating: nil, count: 16)
    var shape: IconShapeKind = .none
    var shapeColorHex: String = "#FFFFFF"
    var iconScale: Double = 0.62
    var showNames: Bool = true
    var nameColorHex: String = "#111111"
    var nameFontSize: Double = 12
    var nameBold: Bool = false
    var gradientStartHex: String = "#A8D8F0"
    var gradientEndHex: String = "#F6C6D8"
    var solidColorHex: String = "#EAF2FB"
    var useSolidColor: Bool = false
    var backgroundImageData: Data?
    var cornerRadius: Double = 28
    var updatedAt: Date = Date()
    // MARK: v1.1.0 styles
    var style: WidgetStyleKind = .grid
    /// Center photo for orbit / clock / dot-ring styles.
    var centerImageData: Data?
    /// Orbit ring speed 0...1 (0 = still). Mapped to a rotation period.
    var rotationSpeed: Double = 0.25
    var groupNames: [String] = ["系统", "影音", "购物", "工具"]
    var groupIcons: [String] = ["house.fill", "play.rectangle.fill", "cart.fill", "wrench.and.screwdriver.fill"]
    /// Group-style icon corner radius in points (at widget scale).
    var iconCornerRadius: Double = 10

    var slotCount: Int { style.slotCount }
    var filledInStyle: Int { slots.prefix(style.slotCount).compactMap { $0 }.count }

    /// Seconds for one full orbit-ring turn; nil = ring stands still.
    var orbitPeriod: Double? {
        guard rotationSpeed > 0.01 else { return nil }
        // 0.01 -> ~110s per turn, 1.0 -> 6s per turn, exponential feel.
        return 110 * pow(6.0 / 110.0, rotationSpeed)
    }

    var filledCount: Int { slots.compactMap { $0 }.count }

    mutating func normalize() {
        if slots.count < 16 { slots += Array(repeating: nil, count: 16 - slots.count) }
        if slots.count > 16 { slots = Array(slots.prefix(16)) }
        let defaultNames = ["系统", "影音", "购物", "工具"]
        let defaultIcons = ["house.fill", "play.rectangle.fill", "cart.fill", "wrench.and.screwdriver.fill"]
        if groupNames.count < 4 { groupNames += Array(defaultNames[groupNames.count...]) }
        if groupIcons.count < 4 { groupIcons += Array(defaultIcons[groupIcons.count...]) }
    }

    /// A fresh set in the given style with sensible defaults.
    static func fresh(style: WidgetStyleKind, name: String) -> WidgetSetConfig {
        var config = WidgetSetConfig(name: name)
        config.style = style
        config.slots = Array(repeating: nil, count: 16)
        switch style {
        case .orbit, .clock, .dotRing:
            config.shape = .circle
            config.showNames = false
        case .grid:
            break
        }
        return config
    }

    static func sample() -> WidgetSetConfig {
        var config = WidgetSetConfig(name: "我的桌面")
        let apps: [(String, String)] = [
            ("com.apple.AppStore", "App Store"), ("com.apple.mobiletimer", "时钟"),
            ("com.apple.mobilesafari", "Safari"), ("com.alipay.iphoneclient", "支付宝"),
            ("com.tencent.mqq", "QQ"), ("com.tencent.xin", "微信"),
            ("com.taobao.taobao4iphone", "淘宝"), ("com.sina.weibo", "微博"),
            ("com.netease.cloudmusic", "网易云音乐"), ("com.qiyi.iphone", "爱奇艺"),
            ("com.laiwang.DingTalk", "钉钉"), ("com.autonavi.amap", "高德地图"),
            ("com.360buy.jdmobile", "京东"), ("com.tencent.tmgp.sgame", "王者荣耀"),
            ("com.tencent.tmgp.pubgmhd", "和平精英"), ("com.xunmeng.pinduoduo", "拼多多")
        ]
        config.slots = apps.map { SlotItem(bundleID: $0.0, name: $0.1) }
        return config
    }
}

extension WidgetSetConfig {
    enum CodingKeys: String, CodingKey {
        case id, name, slots, shape, shapeColorHex, iconScale, showNames
        case nameColorHex, nameFontSize, nameBold, gradientStartHex
        case gradientEndHex, solidColorHex, useSolidColor
        case backgroundImageData, cornerRadius, updatedAt
        case style, centerImageData, rotationSpeed, groupNames, groupIcons
        case iconCornerRadius
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "我的组件"
        // Per-slot tolerant decode: one damaged slot must not fail the
        // whole set (and with it every saved set on the home screen).
        slots = (try c.decodeIfPresent([FailableSlot].self, forKey: .slots))?
            .map { $0.value } ?? Array(repeating: nil, count: 16)
        // Unknown shape raw values (older/newer builds) degrade to none
        // instead of throwing and nuking all sets.
        shape = (try c.decodeIfPresent(String.self, forKey: .shape))
            .flatMap(IconShapeKind.init(rawValue:)) ?? .none
        shapeColorHex = try c.decodeIfPresent(String.self, forKey: .shapeColorHex) ?? "#FFFFFF"
        iconScale = try c.decodeIfPresent(Double.self, forKey: .iconScale) ?? 0.62
        showNames = try c.decodeIfPresent(Bool.self, forKey: .showNames) ?? true
        nameColorHex = try c.decodeIfPresent(String.self, forKey: .nameColorHex) ?? "#111111"
        nameFontSize = try c.decodeIfPresent(Double.self, forKey: .nameFontSize) ?? 12
        nameBold = try c.decodeIfPresent(Bool.self, forKey: .nameBold) ?? false
        gradientStartHex = try c.decodeIfPresent(String.self, forKey: .gradientStartHex) ?? "#A8D8F0"
        gradientEndHex = try c.decodeIfPresent(String.self, forKey: .gradientEndHex) ?? "#F6C6D8"
        solidColorHex = try c.decodeIfPresent(String.self, forKey: .solidColorHex) ?? "#EAF2FB"
        useSolidColor = try c.decodeIfPresent(Bool.self, forKey: .useSolidColor) ?? false
        backgroundImageData = try c.decodeIfPresent(Data.self, forKey: .backgroundImageData)
        cornerRadius = try c.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 28
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        style = (try c.decodeIfPresent(String.self, forKey: .style))
            .flatMap(WidgetStyleKind.init(rawValue:)) ?? .grid
        centerImageData = try c.decodeIfPresent(Data.self, forKey: .centerImageData)
        rotationSpeed = try c.decodeIfPresent(Double.self, forKey: .rotationSpeed) ?? 0.25
        groupNames = try c.decodeIfPresent([String].self, forKey: .groupNames)
            ?? ["系统", "影音", "购物", "工具"]
        groupIcons = try c.decodeIfPresent([String].self, forKey: .groupIcons)
            ?? ["house.fill", "play.rectangle.fill", "cart.fill", "wrench.and.screwdriver.fill"]
        iconCornerRadius = try c.decodeIfPresent(Double.self, forKey: .iconCornerRadius) ?? 10
        normalize()
    }
}

/// Decodes a slot, yielding nil instead of throwing on bad data.
struct FailableSlot: Decodable {
    var value: SlotItem?
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            value = nil
        } else {
            value = try? single.decode(SlotItem.self)
        }
    }
}

/// Decodes a set, yielding nil instead of throwing on bad data, so one
/// damaged set cannot take down every set (v1.1.1 placeholder regression:
/// all-or-nothing decode -> empty sets -> entity query empty ->
/// configuration invalid -> system placeholder, no Edit Widget).
struct FailableSet: Decodable {
    var value: WidgetSetConfig?
    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            value = nil
        } else {
            value = try? single.decode(WidgetSetConfig.self)
        }
    }
}

extension Color {
    init(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        var rgb: UInt64 = 0
        Scanner(string: value).scanHexInt64(&rgb)
        if value.count == 6 {
            self.init(red: Double((rgb >> 16) & 0xFF) / 255,
                      green: Double((rgb >> 8) & 0xFF) / 255,
                      blue: Double(rgb & 0xFF) / 255)
        } else {
            self.init(white: 0.9)
        }
    }

    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
