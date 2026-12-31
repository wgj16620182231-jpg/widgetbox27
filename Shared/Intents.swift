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
    func entities(for identifiers: [WidgetSetEntity.ID]) async throws -> [WidgetSetEntity] {
        let sets = SharedStore.loadSets()
        return identifiers.compactMap { id in
            sets.first(where: { $0.id == id }).map { WidgetSetEntity(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [WidgetSetEntity] {
        SharedStore.loadSets().map { WidgetSetEntity(id: $0.id, name: $0.name) }
    }

    func defaultResult() async -> WidgetSetEntity? {
        SharedStore.loadSets().first.map { WidgetSetEntity(id: $0.id, name: $0.name) }
    }
}

struct SelectSetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "选择组件"
    static var description = IntentDescription("选择桌面上显示哪一套保存的组件")

    @Parameter(title: "组件")
    var set: WidgetSetEntity?

    init() {}
}
