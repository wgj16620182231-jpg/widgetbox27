import Foundation
import UIKit

enum CatalogCategory: String, Codable, CaseIterable {
    case user = "第三方"
    case system = "系统"
    case custom = "我的应用"
}

struct CatalogEntry: Identifiable, Codable, Hashable {
    var name: String
    var bundleID: String
    var category: CatalogCategory
    var version: String?
    var source: String
    var urlScheme: String = ""
    var id: String { bundleID }
}

enum CatalogFilter: String, CaseIterable, Identifiable {
    case recommended = "第三方+签名"
    case all = "全部"
    case user = "第三方"
    case signed = "签名安装"
    case system = "系统"
    case custom = "我的应用"
    var id: String { rawValue }
}

@MainActor
final class AppCatalog: ObservableObject {
    @Published var entries: [CatalogEntry] = []
    @Published var isLoading = false
    @Published var log: [String] = []
    @Published var iconVersion = 0
    @Published var isLookingUp = false
    @Published var lookupDone = 0
    @Published var lookupTotal = 0
    /// Last network-level lookup failure, shown with a retry entry.
    /// A network failure must never be cached as "not in store".
    @Published var lastLookupError: String?
    @Published var lookupEnabled: Bool {
        didSet { UserDefaults.standard.set(lookupEnabled, forKey: "lookupEnabled") }
    }

    private var customApps: [CatalogEntry] = []
    private var nameOverrides: [String: String] = [:]
    private var lookupNames: [String: String] = [:]
    private var notFoundIDs: Set<String> = []
    private var iconMemory: [String: UIImage] = [:]
    private var placeholderFingerprint: Data?
    private var placeholderChecked = false

    private let customKey = "customApps.v1"
    private let overridesKey = "nameOverrides.v1"
    private let lookupNamesKey = "lookupNames.v1"
    private let notFoundKey = "lookupNotFound.v1"

    static let knownAppleNames: [String: String] = [
        "com.apple.Preferences": "设置", "com.apple.camera": "相机",
        "com.apple.mobileslideshow": "照片", "com.apple.mobilecal": "日历",
        "com.apple.mobiletimer": "时钟", "com.apple.Maps": "地图",
        "com.apple.weather": "天气", "com.apple.MobileSMS": "信息",
        "com.apple.mobilephone": "电话", "com.apple.mobilesafari": "Safari",
        "com.apple.mobilemail": "邮件", "com.apple.Music": "音乐",
        "com.apple.AppStore": "App Store", "com.apple.DocumentsApp": "文件",
        "com.apple.mobilenotes": "备忘录", "com.apple.reminders": "提醒事项",
        "com.apple.calculator": "计算器", "com.apple.compass": "指南针",
        "com.apple.VoiceMemos": "语音备忘录", "com.apple.Health": "健康",
        "com.apple.Fitness": "健身", "com.apple.Passbook": "钱包",
        "com.apple.shortcuts": "快捷指令", "com.apple.findmy": "查找",
        "com.apple.tv": "TV", "com.apple.iBooks": "图书",
        "com.apple.podcasts": "播客", "com.apple.news": "新闻",
        "com.apple.MobileAddressBook": "通讯录", "com.apple.facetime": "FaceTime",
        "com.apple.TestFlight": "TestFlight", "com.apple.Translate": "翻译",
        "com.apple.freeform": "无边记", "com.apple.journal": "手记",
        "com.apple.Passwords": "密码", "com.apple.Bridge": "Watch",
        "com.apple.stocks": "股市", "com.apple.measure": "测距仪",
        "com.apple.tips": "提示", "com.apple.Home": "家庭"
    ]

    /// Offline name fallback for common third-party apps, so the list
    /// shows Chinese names even before/without store lookup.
    static let knownAppNames: [String: String] = [
        "com.tencent.xin": "微信", "com.alipay.iphoneclient": "支付宝",
        "com.taobao.taobao4iphone": "淘宝", "com.tencent.mqq": "QQ",
        "com.ss.iphone.ugc.Aweme": "抖音", "com.autonavi.amap": "高德地图",
        "com.360buy.jdmobile": "京东", "com.xunmeng.pinduoduo": "拼多多",
        "com.sina.weibo": "微博", "com.netease.cloudmusic": "网易云音乐",
        "com.qiyi.iphone": "爱奇艺", "com.laiwang.DingTalk": "钉钉",
        "com.tencent.tmgp.sgame": "王者荣耀", "com.tencent.tmgp.pubgmhd": "和平精英",
        "com.atebits.Tweetie2": "X", "ph.telegra.Telegraph": "Telegram",
        "com.google.ios.youtube": "YouTube", "com.burbn.instagram": "Instagram",
        "com.openai.chat": "ChatGPT", "com.google.Gemini": "Gemini",
        "com.deepseek.chat": "DeepSeek", "com.aliyun.ios.tongyi": "千问",
        "com.tencent.yuanbao": "元宝", "com.bot.doubao": "豆包",
        "com.moonshot.kimi": "Kimi", "com.anthropic.claude": "Muse",
        "com.taobao.fleamarket": "闲鱼", "com.baidu.netdisk": "百度网盘",
        "com.baidu.tieba": "百度贴吧", "com.baidu.BaiduMobile": "百度",
        "com.boc.BOCMBCI": "中国银行", "com.bankabc.iphone": "中国农业银行",
        "com.icbc.iphoneclient": "中国工商银行", "com.chinamworld.main": "中国建设银行",
        "cmb.pb": "招商银行", "com.bankcomm.Bankcomm": "交通银行",
        "com.unionpay.chsp": "云闪付", "com.xingin.discover": "小红书",
        "tv.danmaku.bilianime": "哔哩哔哩", "com.zhihu.ios": "知乎",
        "com.meituan.imeituan": "美团", "me.ele.ios.eleme": "饿了么",
        "com.xiaojukeji.didi": "滴滴出行", "com.tencent.live4iphone": "腾讯视频",
        "com.youku.YouKu": "优酷", "com.hunantv.imgo.activity": "芒果TV",
        "com.jiangjia.gif": "快手", "cn.wps.moffice": "WPS Office",
        "com.tencent.qqmusic": "QQ音乐",
        "com.netease.mail": "网易邮箱", "com.ctrip.com": "携程旅行",
        "com.Qunar.iphoneclient8": "去哪儿旅行", "com.sankuai.meituan.takeout": "美团外卖",
        "com.dianping.dpscope": "大众点评", "com.jd.jrapp": "京东金融",
        "com.taobao.idlefish": "闲鱼", "com.eg.android.AlipayGphone": "支付宝",
        "com.ss.iphone.article.News": "今日头条", "com.netease.news": "网易新闻",
        "com.tencent.news": "腾讯新闻", "com.sohu.iPhoneVideo": "搜狐视频",
        "com.cctv.yangshipin.app.iphone": "央视频", "com.migu.miguvideo": "咪咕视频",
        "com.lemon.lv": "剪映", "com.kwai.videoeditor": "快影",
        "com.apple.mobilesafari": "Safari", "com.apple.AppStore": "App Store",
        "com.moyo.widgets": "MoYo", "com.wgj.widgetbox": "六豆组件盒",
        "com.wgj.appidlist": "包名与图标", "com.wgj.shellframe": "套壳工坊",
        "com.wgj.scrollshot": "滚动长截图", "com.wgj.glassplus": "玻璃增强版"
    ]

    static func knownName(for bundleID: String) -> String? {
        knownAppNames[bundleID] ?? knownAppleNames[bundleID]
    }

    init() {
        lookupEnabled = UserDefaults.standard.object(forKey: "lookupEnabled") as? Bool ?? true
        loadPersisted()
    }

    // MARK: - Persistence

    private func loadPersisted() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: customKey),
           let decoded = try? JSONDecoder().decode([CatalogEntry].self, from: data) {
            customApps = decoded
        }
        nameOverrides = defaults.dictionary(forKey: overridesKey) as? [String: String] ?? [:]
        lookupNames = defaults.dictionary(forKey: lookupNamesKey) as? [String: String] ?? [:]
        notFoundIDs = Set(defaults.stringArray(forKey: notFoundKey) ?? [])
        // v1.0.0 recorded network failures as "not in store", poisoning
        // the cache (every store app got a 签名 badge). Clear it once.
        if !defaults.bool(forKey: "lookupNotFound.reset.v101") {
            notFoundIDs = []
            defaults.removeObject(forKey: notFoundKey)
            defaults.set(true, forKey: "lookupNotFound.reset.v101")
        }
    }

    private func persist() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(customApps) {
            defaults.set(data, forKey: customKey)
        }
        defaults.set(nameOverrides, forKey: overridesKey)
        defaults.set(lookupNames, forKey: lookupNamesKey)
        defaults.set(Array(notFoundIDs), forKey: notFoundKey)
    }

    private var iconCacheDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("WidgetBoxIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func iconFile(_ bundleID: String, custom: Bool) -> URL {
        iconCacheDir.appendingPathComponent((custom ? "custom-" : "store-")
            + bundleID.replacingOccurrences(of: "/", with: "_") + ".png")
    }

    // MARK: - Enumeration (reuses the route verified on the user's 27.2)

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var lines: [String] = []
        lines.append("设备 iOS \(UIDevice.current.systemVersion) / \(UIDevice.current.model)")
        lines.append("本应用 Bundle ID: \(Bundle.main.bundleIdentifier ?? "未知")")
        var found: [String: CatalogEntry] = [:]

        let hotdogLog = NSMutableArray()
        let hotdogApps = await Task.detached(priority: .userInitiated) {
            HotdogCore.enumerateInstalledApps(withLog: hotdogLog, carrierFolderPath: nil)
        }.value
        lines.append(contentsOf: ((hotdogLog as? [String]) ?? []).map { "[识别] \($0)" })
        for dict in hotdogApps {
            if let entry = Self.entry(from: dict, source: "全部应用识别") {
                found[entry.bundleID] = entry
            }
        }
        lines.append("识别路线一: \(hotdogApps.count) 个")

        let lsLog = NSMutableArray()
        let lsApps = await Task.detached(priority: .userInitiated) {
            PrivateAPIHelper.installedAppsViaLaunchServices(withLog: lsLog)
        }.value
        lines.append(contentsOf: ((lsLog as? [String]) ?? []).map { "[LaunchServices] \($0)" })
        for dict in lsApps {
            guard let entry = Self.entry(from: dict, source: "LaunchServices") else { continue }
            if found[entry.bundleID] == nil {
                found[entry.bundleID] = entry
            } else if var existing = found[entry.bundleID],
                      Self.isPoorName(existing.name, bundleID: existing.bundleID),
                      !Self.isPoorName(entry.name, bundleID: entry.bundleID) {
                existing.name = entry.name
                found[entry.bundleID] = existing
            }
        }
        lines.append("识别路线二: \(lsApps.count) 个")

        for app in customApps {
            found[app.bundleID] = app
        }
        if let ownID = Bundle.main.bundleIdentifier, found[ownID] == nil {
            found[ownID] = CatalogEntry(name: "六豆组件盒", bundleID: ownID,
                                        category: .user, version: "1.1.0", source: "本应用")
        }
        if found.count <= 2 {
            for (bundleID, name) in Self.commonApps where found[bundleID] == nil {
                found[bundleID] = CatalogEntry(name: name, bundleID: bundleID,
                                               category: .user, version: nil, source: "内置常用清单（识别失败兜底）")
            }
            lines.append("识别结果太少，已加入内置常用清单兜底，请看诊断页")
        }

        // Repair names: overrides > cached store names > known Apple names.
        for (bundleID, var entry) in found {
            if let override = nameOverrides[bundleID] {
                entry.name = override
            } else if Self.isPoorName(entry.name, bundleID: bundleID) {
                if let cached = lookupNames[bundleID] {
                    entry.name = cached
                } else if let known = Self.knownName(for: bundleID) {
                    entry.name = known
                } else if let localized = PrivateAPIHelper.localizedName(forBundleID: bundleID),
                          !localized.isEmpty, localized != bundleID {
                    entry.name = localized
                }
            }
            found[bundleID] = entry
        }

        entries = Array(found.values)
        sortEntries()
        iconVersion += 1
        lines.append("合计识别 \(entries.count) 个（第三方 \(count(of: .user))、系统 \(count(of: .system))、我的应用 \(count(of: .custom))）")
        log = lines

        if lookupEnabled {
            await lookupMissing()
        }
    }

    private static func entry(from dict: [String: String], source: String) -> CatalogEntry? {
        guard let bundleID = dict["bundleID"], !bundleID.isEmpty else { return nil }
        let category: CatalogCategory
        switch dict["category"] {
        case "system": category = .system
        case "user": category = .user
        default: category = bundleID.hasPrefix("com.apple.") ? .system : .user
        }
        var name = dict["name"] ?? bundleID
        if isPoorName(name, bundleID: bundleID), let known = knownName(for: bundleID) {
            name = known
        }
        return CatalogEntry(name: name, bundleID: bundleID, category: category,
                            version: dict["version"], source: source)
    }

    static func isPoorName(_ name: String, bundleID: String) -> Bool {
        name.isEmpty || name == bundleID
            || name == bundleID.split(separator: ".").last.map(String.init)
    }

    static let commonApps: [(String, String)] = [
        ("com.tencent.xin", "微信"), ("com.alipay.iphoneclient", "支付宝"),
        ("com.tencent.mqq", "QQ"), ("com.taobao.taobao4iphone", "淘宝"),
        ("com.sina.weibo", "微博"), ("com.ss.iphone.ugc.Aweme", "抖音"),
        ("com.xingin.discover", "小红书"), ("com.autonavi.amap", "高德地图"),
        ("com.360buy.jdmobile", "京东"), ("com.xunmeng.pinduoduo", "拼多多"),
        ("com.netease.cloudmusic", "网易云音乐"), ("com.qiyi.iphone", "爱奇艺"),
        ("com.laiwang.DingTalk", "钉钉"), ("com.apple.mobilesafari", "Safari"),
        ("com.apple.AppStore", "App Store"), ("com.apple.mobiletimer", "时钟")
    ]

    func count(of category: CatalogCategory) -> Int {
        entries.filter { $0.category == category }.count
    }

    func isSignedGuess(_ entry: CatalogEntry) -> Bool {
        if entry.category == .custom { return true }
        if entry.bundleID.hasPrefix("com.wgj.") { return true }
        return entry.category == .user && notFoundIDs.contains(entry.bundleID)
    }

    func filtered(_ filter: CatalogFilter, search: String) -> [CatalogEntry] {
        var result = entries
        switch filter {
        case .recommended: result = result.filter { $0.category != .system }
        case .all: break
        case .user: result = result.filter { $0.category == .user }
        case .signed: result = result.filter { isSignedGuess($0) }
        case .system: result = result.filter { $0.category == .system }
        case .custom: result = result.filter { $0.category == .custom }
        }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !query.isEmpty {
            result = result.filter {
                $0.name.lowercased().contains(query) || $0.bundleID.lowercased().contains(query)
            }
        }
        return result
    }

    private func sortEntries() {
        entries.sort {
            let poor0 = Self.isPoorName($0.name, bundleID: $0.bundleID)
            let poor1 = Self.isPoorName($1.name, bundleID: $1.bundleID)
            if poor0 != poor1 { return !poor0 }
            if $0.category != $1.category { return $0.category.rawValue < $1.category.rawValue }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Icons

    func icon(for entry: CatalogEntry) -> UIImage {
        if let hit = iconMemory[entry.bundleID] { return hit }
        for custom in [true, false] {
            if let data = try? Data(contentsOf: iconFile(entry.bundleID, custom: custom)),
               let image = UIImage(data: data) {
                iconMemory[entry.bundleID] = image
                return image
            }
        }
        if let image = systemIcon(for: entry.bundleID) {
            iconMemory[entry.bundleID] = image
            return image
        }
        // Do not pin the placeholder in memory: a later lookup may fill
        // in the real icon (appidlist learned this on device).
        return ImageHelpers.placeholderImage(name: entry.name, bundleID: entry.bundleID)
    }

    func hasRealIcon(_ entry: CatalogEntry) -> Bool {
        if FileManager.default.fileExists(atPath: iconFile(entry.bundleID, custom: true).path) { return true }
        if FileManager.default.fileExists(atPath: iconFile(entry.bundleID, custom: false).path) { return true }
        return systemIcon(for: entry.bundleID) != nil
    }

    private func systemIcon(for bundleID: String) -> UIImage? {
        let scale = UIScreen.main.scale
        guard let image = PrivateAPIHelper.systemIcon(forBundleID: bundleID, scale: scale) else {
            return nil
        }
        if !placeholderChecked {
            placeholderChecked = true
            let fakeID = "com.wgj.nonexistent.\(UUID().uuidString)"
            if let fake = PrivateAPIHelper.systemIcon(forBundleID: fakeID, scale: scale) {
                placeholderFingerprint = fingerprint(fake)
            }
        }
        if let fp = placeholderFingerprint, fingerprint(image) == fp { return nil }
        return image
    }

    private func fingerprint(_ image: UIImage) -> Data? {
        let size = CGSize(width: 16, height: 16)
        let renderer = UIGraphicsImageRenderer(size: size)
        let small = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return small.pngData()
    }

    func setCustomIcon(_ image: UIImage, for bundleID: String) {
        if let data = ImageHelpers.resizedPNGData(image, maxSide: 256) {
            try? data.write(to: iconFile(bundleID, custom: true), options: .atomic)
        }
        iconMemory.removeValue(forKey: bundleID)
        iconVersion += 1
    }

    /// User-replaced icon (e.g. a transparent PNG) remembered per app;
    /// it wins over the store icon everywhere, including future picks.
    func hasCustomIcon(_ bundleID: String) -> Bool {
        FileManager.default.fileExists(atPath: iconFile(bundleID, custom: true).path)
    }

    func removeCustomIcon(for bundleID: String) {
        try? FileManager.default.removeItem(at: iconFile(bundleID, custom: true))
        iconMemory.removeValue(forKey: bundleID)
        iconVersion += 1
    }

    func setNameOverride(_ name: String, for bundleID: String) {
        nameOverrides[bundleID] = name
        if let index = entries.firstIndex(where: { $0.bundleID == bundleID }) {
            entries[index].name = name
        }
        persist()
        sortEntries()
    }

    // MARK: - Custom apps

    func addCustomApp(bundleID: String, name: String, icon: UIImage?, urlScheme: String) {
        let entry = CatalogEntry(name: name, bundleID: bundleID, category: .custom,
                                 version: nil, source: "自定义添加", urlScheme: urlScheme)
        customApps.removeAll { $0.bundleID == bundleID }
        customApps.append(entry)
        if let icon { setCustomIcon(icon, for: bundleID) }
        nameOverrides[bundleID] = name
        if let index = entries.firstIndex(where: { $0.bundleID == bundleID }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
        persist()
        sortEntries()
        iconVersion += 1
    }

    func deleteCustomApp(_ entry: CatalogEntry) {
        customApps.removeAll { $0.bundleID == entry.bundleID }
        entries.removeAll { $0.bundleID == entry.bundleID && $0.category == .custom }
        persist()
    }

    func slot(from entry: CatalogEntry) -> SlotItem {
        SlotItem(bundleID: entry.bundleID, name: entry.name,
                 iconData: ImageHelpers.resizedPNGData(icon(for: entry), maxSide: 192),
                 urlScheme: entry.urlScheme,
                 isCustom: entry.category == .custom,
                 customIcon: hasCustomIcon(entry.bundleID))
    }

    // MARK: - App Store lookup (locale region, then CN, then US)

    /// Manual retry entry: clears the not-in-store cache and placeholder
    /// icons, then runs lookup again. Used after a network failure.
    func retryLookup() async {
        notFoundIDs = []
        iconMemory = iconMemory.filter { hasRealIconFile($0.key) }
        persist()
        iconVersion += 1
        await lookupMissing()
    }

    private func hasRealIconFile(_ bundleID: String) -> Bool {
        FileManager.default.fileExists(atPath: iconFile(bundleID, custom: true).path)
            || FileManager.default.fileExists(atPath: iconFile(bundleID, custom: false).path)
    }

    func lookupMissing() async {
        guard lookupEnabled, !isLookingUp else { return }
        var seen = Set<String>()
        let missing = entries.filter { entry in
            guard seen.insert(entry.bundleID).inserted else { return false }
            guard !entry.bundleID.hasPrefix("com.apple.") else { return false }
            guard entry.category != .custom else { return false }
            return Self.isPoorName(entry.name, bundleID: entry.bundleID) || !hasRealIcon(entry)
        }.map(\.bundleID)
        guard !missing.isEmpty else { return }

        isLookingUp = true
        lookupDone = 0
        lookupTotal = missing.count
        defer { isLookingUp = false }

        var remaining = missing
        var resolved = Set<String>()
        var networkFailed = false
        for region in Self.lookupRegions() {
            if remaining.isEmpty { break }
            var stillMissing: [String] = []
            for batchStart in stride(from: 0, to: remaining.count, by: 50) {
                let batch = Array(remaining[batchStart..<min(batchStart + 50, remaining.count)])
                let result = await lookupBatch(batch, region: region)
                if result.networkFailed { networkFailed = true }
                for (bundleID, name) in result.names {
                    if lookupNames[bundleID] == nil { lookupNames[bundleID] = name }
                    if let index = entries.firstIndex(where: { $0.bundleID == bundleID }),
                       Self.isPoorName(entries[index].name, bundleID: bundleID) {
                        entries[index].name = name
                    }
                    resolved.insert(bundleID)
                    iconMemory.removeValue(forKey: bundleID)
                }
                for (bundleID, urlString) in result.artwork {
                    if await downloadArtwork(urlString, bundleID: bundleID) {
                        resolved.insert(bundleID)
                        iconMemory.removeValue(forKey: bundleID)
                    }
                }
                lookupDone = resolved.count
                iconVersion += 1
                stillMissing.append(contentsOf: batch.filter { !resolved.contains($0) })
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            remaining = stillMissing
            // Offline: further regions will fail the same way; stop and
            // let the user retry instead of burning time.
            if networkFailed && resolved.isEmpty { break }
        }
        if networkFailed && resolved.isEmpty {
            // Never cache a network failure as "not in store".
            lastLookupError = "补全失败：网络不通（商店接口连不上）。请确认手机能上网，并到 设置 → 蜂窝网络/Wi-Fi 里允许「六豆组件盒」联网，然后点重新补全。"
            log.append("商店补全因网络失败中止，没有把失败记成查不到；联网后点重新补全即可")
        } else {
            lastLookupError = nil
            notFoundIDs.formUnion(remaining)
            notFoundIDs.subtract(resolved)
            log.append("商店补全完成：查到 \(resolved.count) 个，没查到 \(remaining.count) 个（签名/下架应用正常，会归入签名安装筛选）")
        }
        persist()
        sortEntries()
        iconVersion += 1
    }

    private static func lookupRegions() -> [String] {
        var regions: [String] = []
        if let region = Locale.current.region?.identifier, !region.isEmpty {
            regions.append(region)
        }
        for fallback in ["CN", "US"] where !regions.contains(fallback) {
            regions.append(fallback)
        }
        return regions
    }

    /// Same session shape that worked in 包名与图标 v1.1 on this device:
    /// ephemeral, bounded timeouts, waits for connectivity.
    private static let lookupSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 6
        config.waitsForConnectivity = true
        config.allowsCellularAccess = true
        return URLSession(configuration: config)
    }()

    private func lookupBatch(_ bundleIDs: [String], region: String)
        async -> (names: [String: String], artwork: [String: String], networkFailed: Bool) {
        var names: [String: String] = [:]
        var artwork: [String: String] = [:]
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: bundleIDs.joined(separator: ",")),
            URLQueryItem(name: "country", value: region)
        ]
        guard let url = components.url else { return (names, artwork, false) }
        do {
            let (data, response) = try await Self.lookupSession.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                log.append("商店补全 HTTP \(http.statusCode)（\(region)）")
                return (names, artwork, http.statusCode >= 500)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]] else {
                log.append("商店补全返回无法解析（\(region)）")
                return (names, artwork, false)
            }
            for item in results {
                guard let bundleID = item["bundleId"] as? String,
                      bundleIDs.contains(bundleID) else { continue }
                if let trackName = item["trackName"] as? String, !trackName.isEmpty {
                    names[bundleID] = trackName
                }
                if let art = (item["artworkUrl512"] as? String) ?? (item["artworkUrl100"] as? String) {
                    artwork[bundleID] = art
                }
            }
        } catch {
            log.append("商店补全请求失败（\(region)）: \(error.localizedDescription)")
            return (names, artwork, true)
        }
        return (names, artwork, false)
    }

    private func downloadArtwork(_ urlString: String, bundleID: String) async -> Bool {
        let dest = iconFile(bundleID, custom: false)
        if FileManager.default.fileExists(atPath: dest.path) { return true }
        var candidates = [urlString]
        if urlString.contains("512x512bb") {
            candidates.insert(urlString
                .replacingOccurrences(of: "512x512bb.jpg", with: "1024x1024bb.png")
                .replacingOccurrences(of: "512x512bb.png", with: "1024x1024bb.png"), at: 0)
        }
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            do {
                let (data, response) = try await Self.lookupSession.data(from: url)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 { continue }
                guard let image = UIImage(data: data), image.size.width >= 100,
                      let png = ImageHelpers.resizedPNGData(image, maxSide: 512) else { continue }
                try png.write(to: dest, options: .atomic)
                return true
            } catch {
                continue
            }
        }
        return false
    }

    /// Refresh a saved slot's name/icon from the catalog after lookup
    /// fills them in. Hand-uploaded slot icons are never overwritten.
    func refreshedSlot(_ slot: SlotItem) -> SlotItem {
        guard let entry = entries.first(where: { $0.bundleID == slot.bundleID }) else {
            return slot
        }
        var slot = slot
        if Self.isPoorName(slot.name, bundleID: slot.bundleID),
           !Self.isPoorName(entry.name, bundleID: entry.bundleID) {
            slot.name = entry.name
        }
        if !slot.customIcon, hasRealIcon(entry) {
            slot.iconData = ImageHelpers.resizedPNGData(icon(for: entry), maxSide: 192)
        }
        return slot
    }
}
