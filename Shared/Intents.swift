import AppIntents
import Foundation

struct OpenAppIntent: AppIntent {
    static var title: LocalizedStringResource = "打开应用"
    static var description = IntentDescription("按 Bundle ID 直接打开目标应用")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Bundle ID")
    var bundleID: String
    @Parameter(title: "应用名称")
    var appName: String
    @Parameter(title: "URL Scheme")
    var urlScheme: String

    init() {
        bundleID = ""
        appName = ""
        urlScheme = ""
    }

    init(bundleID: String, appName: String, urlScheme: String) {
        self.bundleID = bundleID
        self.appName = appName
        self.urlScheme = urlScheme
    }

    func perform() async throws -> some IntentResult {
        _ = PrivateLaunch.open(bundleID: bundleID, name: appName, urlScheme: urlScheme)
        return .result()
    }
}

struct WidgetSetEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "组件")
    static var defaultQuery = WidgetSetQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct WidgetSetQuery: EntityQuery {
    // Never return empty for a stored identifier and never throw: an
    // unresolved configuration entity makes the system treat the
    // widget as unconfigurable (redacted placeholder, no Edit Widget
    // in the long-press menu). Unknown ids resolve to a fallback
    // entity; the provider renders the most recent set for them.
    // Metadata only: decoding every set's icon data here can blow
    // the extension memory budget.
    func entities(for identifiers: [WidgetSetEntity.ID]) async throws -> [WidgetSetEntity] {
        let metadata = SharedStore.loadSetMetadata()
        return identifiers.map { id in
            if let match = metadata.first(where: { $0.id == id }) {
                return WidgetSetEntity(id: match.id, name: "\(match.name) · \(match.styleRaw)")
            }
            return WidgetSetEntity(id: id, name: "最近编辑的组件")
        }
    }

    func suggestedEntities() async throws -> [WidgetSetEntity] {
        let metadata = SharedStore.loadSetMetadata()
            .sorted(by: { $0.updatedAt > $1.updatedAt })
        if metadata.isEmpty {
            let sample = WidgetSetConfig.sample()
            return [WidgetSetEntity(id: sample.id, name: "\(sample.name) · \(sample.style.rawValue)")]
        }
        return metadata.map { WidgetSetEntity(id: $0.id, name: "\($0.name) · \($0.styleRaw)") }
    }

    func defaultResult() async -> WidgetSetEntity? {
        if let meta = SharedStore.loadSetMetadata()
            .max(by: { $0.updatedAt < $1.updatedAt }) {
            return WidgetSetEntity(id: meta.id, name: "\(meta.name) · \(meta.styleRaw)")
        }
        let sample = WidgetSetConfig.sample()
        return WidgetSetEntity(id: sample.id, name: "\(sample.name) · \(sample.style.rawValue)")
    }
}

struct SelectSetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "选择组件"
    static var description = IntentDescription("选择桌面上显示哪一套保存的组件")

    @Parameter(title: "组件")
    var set: WidgetSetEntity?

    init() {}
}

/// Tapping the orbit / dot-ring center on the home screen. Widgets get
/// no swipe gesture from the system, so this is the desktop substitute
/// for the in-app flick-to-spin: each tap advances the ring one slot.
struct RotateOrbitIntent: AppIntent {
    static var title: LocalizedStringResource = "转动图标环"
    static var description = IntentDescription("让轨道图标环转一格")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "组件 ID")
    var setID: String

    init() { setID = "" }
    init(setID: String) { self.setID = setID }

    func perform() async throws -> some IntentResult {
        _ = SharedStore.advanceOrbitStep(forSet: setID)
        SharedStore.updateDiag { $0.lastOrbitTapAt = Date() }
        return .result()
    }
}
