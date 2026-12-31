import Foundation
import Security

/// Shared storage between the app and the widget extension.
///
/// Signing tools sometimes rewrite the App Group identifier. To survive
/// that, the entitled groups are read back from our own entitlements
/// (SecTask) and every candidate is tried, instead of trusting the
/// hard-coded group id alone.
enum SharedStore {
    static let declaredGroup = "group.com.wgj.widgetbox"
    private static let setsFile = "widget-sets.json"
    private static let diagFile = "widget-diag.json"

    static func entitledGroups() -> [String] {
        typealias SecTaskCreateFromSelfFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias SecTaskCopyValueFn = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let createSym = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySym = dlsym(handle, "SecTaskCopyValueForEntitlement") else {
            return []
        }
        let create = unsafeBitCast(createSym, to: SecTaskCreateFromSelfFn.self)
        let copy = unsafeBitCast(copySym, to: SecTaskCopyValueFn.self)
        guard let task = create(nil)?.takeRetainedValue() else { return [] }
        let key = "com.apple.security.application-groups" as CFString
        guard let value = copy(task, key, nil)?.takeRetainedValue() else { return [] }
        if let groups = value as? [String] { return groups }
        if let group = value as? String { return [group] }
        return []
    }

    static func groupCandidates() -> [String] {
        var seen = Set<String>()
        return (entitledGroups() + [declaredGroup]).filter { seen.insert($0).inserted }
    }

    // Cached: entitledGroups() dlopens Security and reads entitlements;
    // the widget timeline path must stay cheap or the system gives up
    // and leaves the redacted placeholder on the home screen.
    private static let cachedContainerURL: URL? = {
        for group in groupCandidates() {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                return url
            }
        }
        return nil
    }()

    /// First group container that exists and is writable.
    static func containerURL() -> URL? { cachedContainerURL }

    static func groupStatus() -> (reachable: Bool, detail: String) {
        let entitled = entitledGroups()
        var lines: [String] = []
        lines.append("声明的 App Group: \(declaredGroup)")
        lines.append("签名里实际的 App Group: \(entitled.isEmpty ? "读不到（可能被签名工具剥离）" : entitled.joined(separator: ", "))")
        if let url = containerURL() {
            let probe = url.appendingPathComponent(".write-probe")
            do {
                try Data("ok".utf8).write(to: probe, options: .atomic)
                try? FileManager.default.removeItem(at: probe)
                lines.append("共享容器可达且可写: \(url.path)")
                return (true, lines.joined(separator: "\n"))
            } catch {
                lines.append("共享容器存在但写入失败: \(error.localizedDescription)")
                return (false, lines.joined(separator: "\n"))
            }
        }
        lines.append("共享容器不可达：小组件将读不到保存的组件。请确认签名时没有删除小组件扩展、没有剥离 App Group。")
        return (false, lines.joined(separator: "\n"))
    }

    // MARK: - Widget sets

    /// True when a sets file exists on disk, even if it cannot be
    /// decoded. The app must never seed-overwrite an existing file:
    /// a decode failure would otherwise erase every saved set.
    static func setsFileExists() -> Bool {
        guard let url = containerURL()?.appendingPathComponent(setsFile) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func loadSets() -> [WidgetSetConfig] {
        guard let url = containerURL()?.appendingPathComponent(setsFile),
              let data = try? Data(contentsOf: url) else {
            return []
        }
        // Per-set tolerant decode: one damaged set (unknown style/shape
        // raw value from another build, truncated slot, ...) must not
        // fail the whole array. All-or-nothing decode returning [] made
        // the entity query return nothing, invalidated the widget
        // configuration, and left the system placeholder with no
        // Edit Widget option (v1.1.1 regression).
        if let decoded = try? JSONDecoder().decode([FailableSet].self, from: data) {
            var sets = decoded.compactMap { $0.value }
            for index in sets.indices { sets[index].normalize() }
            if !sets.isEmpty { return sets }
        }
        // Last resort: salvage any single set object in the file.
        if let single = try? JSONDecoder().decode(WidgetSetConfig.self, from: data) {
            var set = single
            set.normalize()
            return [set]
        }
        return []
    }

    /// The set the widget should render right now; never nil, so the
    /// provider always returns a renderable entry.
    static func renderableSet(withID id: String?) -> WidgetSetConfig {
        set(withID: id) ?? mostRecentSet() ?? .sample()
    }

    @discardableResult
    static func saveSets(_ sets: [WidgetSetConfig]) -> Bool {
        guard let dir = containerURL() else { return false }
        do {
            let data = try JSONEncoder().encode(sets)
            try data.write(to: dir.appendingPathComponent(setsFile), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    static func set(withID id: String?) -> WidgetSetConfig? {
        let sets = loadSets()
        if let id, let match = sets.first(where: { $0.id == id }) { return match }
        // No (or stale) selection: show the most recently edited set,
        // not sets.first. Otherwise a freshly made orbit/clock set
        // added to the home screen without long-press selection kept
        // showing the old first (square grid) set.
        return sets.max(by: { $0.updatedAt < $1.updatedAt })
    }

    static func mostRecentSet() -> WidgetSetConfig? {
        loadSets().max(by: { $0.updatedAt < $1.updatedAt })
    }

    // MARK: - Diagnostics written by the widget extension / intents

    struct DiagRecord: Codable {
        var updatedAt: Date = Date()
        var descriptorClassFound: Bool?
        var descriptorHookInstalled: Bool?
        var exportedObjectClassFound: Bool?
        var descriptorTransformCount: Int?
        var descriptorLastError: String?
        var lastKindSeen: String?
        var lastOpenBundleID: String?
        var lastOpenName: String?
        var lastOpenMethod: String?
        var lastOpenSuccess: Bool?
        var lastOpenAt: Date?
        var note: String?
        var clockEffectAvailable: Bool?
        var lastOrbitTapAt: Date?
        var lastSetName: String?
        var lastSetStyle: String?
    }

    static func loadDiag() -> DiagRecord {
        guard let url = containerURL()?.appendingPathComponent(diagFile),
              let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(DiagRecord.self, from: data) else {
            return DiagRecord()
        }
        return record
    }

    static func updateDiag(_ mutate: (inout DiagRecord) -> Void) {
        guard let dir = containerURL() else { return }
        var record = loadDiag()
        mutate(&record)
        record.updatedAt = Date()
        if let data = try? JSONEncoder().encode(record) {
            try? data.write(to: dir.appendingPathComponent(diagFile), options: .atomic)
        }
    }

    // MARK: - Orbit ring manual step (tap center on the home screen)
    //
    // Home-screen widgets get no swipe gestures, so tapping the orbit
    // center advances the ring by one slot through an AppIntent. The
    // step count lives in the shared container, keyed by set id.

    private static let orbitFile = "orbit-steps.json"

    static func orbitStep(forSet id: String) -> Int {
        guard let url = containerURL()?.appendingPathComponent(orbitFile),
              let data = try? Data(contentsOf: url),
              let steps = try? JSONDecoder().decode([String: Int].self, from: data) else {
            return 0
        }
        return steps[id] ?? 0
    }

    @discardableResult
    static func advanceOrbitStep(forSet id: String) -> Int {
        guard let dir = containerURL() else { return 0 }
        let url = dir.appendingPathComponent(orbitFile)
        var steps: [String: Int] = [:]
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: Int].self, from: data) {
            steps = decoded
        }
        let next = (steps[id] ?? 0) + 1
        steps[id] = next
        if let data = try? JSONEncoder().encode(steps) {
            try? data.write(to: url, options: .atomic)
        }
        return next
    }
}
