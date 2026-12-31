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

    // Cache the entitled group list only (dlopen + entitlement read is
    // the expensive part). Container choice itself is re-evaluated on
    // every access: signing tools rewrite the App Group into several
    // group.<hash>.N identifiers, and the app process and the widget
    // extension do not always list them in the same order. Picking
    // "the first candidate" in each process can land the two processes
    // in DIFFERENT containers, so the widget reads an empty/stale sets
    // file while the app writes another one. Instead: prefer the
    // candidate whose sets file is newest, and write sets to every
    // candidate container so whichever one the extension picks, the
    // data is there.
    private static let cachedGroups: [String] = {
        var seen = Set<String>()
        return (entitledGroups() + [declaredGroup]).filter { seen.insert($0).inserted }
    }()

    static func candidateContainerURLs() -> [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        for group in cachedGroups {
            if let url = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group),
               seen.insert(url.path).inserted {
                urls.append(url)
            }
        }
        return urls
    }

    /// Existing sets files across all candidate containers, newest first.
    static func setsFileURLs() -> [URL] {
        candidateContainerURLs()
            .map { $0.appendingPathComponent(setsFile) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted {
                let a = (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date ?? .distantPast
                let b = (try? FileManager.default.attributesOfItem(atPath: $1.path))?[.modificationDate] as? Date ?? .distantPast
                return a > b
            }
    }

    /// Container holding the newest sets file, else the first candidate.
    static func containerURL() -> URL? {
        if let newest = setsFileURLs().first {
            return newest.deletingLastPathComponent()
        }
        return candidateContainerURLs().first
    }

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
        !setsFileURLs().isEmpty
    }

    /// Copy the newest sets file aside (once per distinct size) so a
    /// bad decode / overwrite can never silently erase the only copy.
    static func backupSetsFile() {
        guard let newest = setsFileURLs().first,
              let size = (try? FileManager.default.attributesOfItem(
                atPath: newest.path))?[.size] as? Int else { return }
        let backup = newest.deletingLastPathComponent()
            .appendingPathComponent("widget-sets-backup-\(size).json")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try? FileManager.default.copyItem(at: newest, to: backup)
        }
    }

    private static func decodeSets(from data: Data) -> [WidgetSetConfig] {
        // Per-set tolerant decode: one damaged set (unknown style/shape
        // raw value from another build, truncated slot, ...) must not
        // fail the whole array.
        if let decoded = try? JSONDecoder().decode([FailableSet].self, from: data) {
            var sets = decoded.compactMap { $0.value }
            for index in sets.indices { sets[index].normalize() }
            if !sets.isEmpty { return sets }
        }
        if let single = try? JSONDecoder().decode(WidgetSetConfig.self, from: data) {
            var set = single
            set.normalize()
            return [set]
        }
        return []
    }

    static func loadSets() -> [WidgetSetConfig] {
        // Newest file first; if it does not decode, fall back to an
        // older candidate container's copy instead of returning [].
        for url in setsFileURLs() {
            if let data = try? Data(contentsOf: url) {
                let sets = decodeSets(from: data)
                if !sets.isEmpty { return sets }
            }
        }
        return []
    }

    /// Lightweight per-set metadata parsed WITHOUT decoding the icon /
    /// photo Data fields. The widget extension has a tight memory
    /// budget; decoding every set's base64 icons just to list names
    /// (entity query) or pick one set can get the extension killed,
    /// which leaves the redacted placeholder on the home screen.
    struct SetMetadata {
        var id: String
        var name: String
        var styleRaw: String
        var updatedAt: Date
        var filled: Int
    }

    static func loadSetMetadata() -> [SetMetadata] {
        for url in setsFileURLs() {
            guard let data = try? Data(contentsOf: url),
                  let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
                  !array.isEmpty else { continue }
            return array.compactMap { dict in
                guard let id = dict["id"] as? String else { return nil }
                let slots = dict["slots"] as? [Any] ?? []
                return SetMetadata(
                    id: id,
                    name: dict["name"] as? String ?? "我的组件",
                    styleRaw: dict["style"] as? String ?? WidgetStyleKind.grid.rawValue,
                    // JSONEncoder's default date strategy: seconds
                    // since the 2001 reference date.
                    updatedAt: Date(timeIntervalSinceReferenceDate:
                        (dict["updatedAt"] as? NSNumber)?.doubleValue ?? 0),
                    filled: slots.filter { !($0 is NSNull) }.count)
            }
        }
        return []
    }

    /// Decode exactly one set (by id, else most recently edited) by
    /// slicing its dictionary out of the file first, so the extension
    /// never materializes every other set's icon data.
    static func loadSingleSet(id: String?) -> WidgetSetConfig? {
        for url in setsFileURLs() {
            guard let data = try? Data(contentsOf: url),
                  let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
                  !array.isEmpty else { continue }
            let dict: [String: Any]?
            if let id, let match = array.first(where: { $0["id"] as? String == id }) {
                dict = match
            } else {
                dict = array.max {
                    (($0["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
                        < (($1["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
                }
            }
            if let dict,
               let slice = try? JSONSerialization.data(withJSONObject: dict),
               var set = try? JSONDecoder().decode(WidgetSetConfig.self, from: slice) {
                set.normalize()
                return set
            }
        }
        // Fall back to the full tolerant decode.
        let sets = loadSets()
        if let id, let match = sets.first(where: { $0.id == id }) { return match }
        return sets.max(by: { $0.updatedAt < $1.updatedAt })
    }

    /// The set the widget should render right now; never nil, so the
    /// provider always returns a renderable entry.
    static func renderableSet(withID id: String?) -> WidgetSetConfig {
        loadSingleSet(id: id) ?? .sample()
    }

    @discardableResult
    static func saveSets(_ sets: [WidgetSetConfig]) -> Bool {
        let dirs = candidateContainerURLs()
        guard !dirs.isEmpty, let data = try? JSONEncoder().encode(sets) else {
            return false
        }
        // Write to EVERY candidate container: app and extension may
        // resolve the rewritten App Groups in different orders, and
        // this guarantees the extension finds the same data.
        var wrote = false
        for dir in dirs {
            if (try? data.write(to: dir.appendingPathComponent(setsFile),
                                options: .atomic)) != nil {
                wrote = true
            }
        }
        return wrote
    }

    static func set(withID id: String?) -> WidgetSetConfig? {
        loadSingleSet(id: id)
    }

    static func mostRecentSet() -> WidgetSetConfig? {
        loadSingleSet(id: nil)
    }

    /// Human-readable sets diagnostics for the diagnostics page:
    /// candidate containers, file sizes, decode result, per-set
    /// style / filled count. Lets a screenshot pinpoint data loss.
    static func setsDiagnostics() -> String {
        var lines: [String] = []
        let candidates = candidateContainerURLs()
        lines.append("候选共享容器 \(candidates.count) 个")
        for url in setsFileURLs() {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int) ?? 0
            let mtime = (attrs?[.modificationDate] as? Date)?
                .formatted(date: .numeric, time: .standard) ?? "?"
            lines.append("数据文件 \(size / 1024) KB · \(mtime) · \(url.deletingLastPathComponent().lastPathComponent)")
        }
        if setsFileURLs().isEmpty {
            lines.append("没有找到套装数据文件")
        }
        let metadata = loadSetMetadata()
        let decoded = loadSets()
        lines.append("文件里 \(metadata.count) 套，成功解码 \(decoded.count) 套")
        for meta in metadata {
            lines.append("· \(meta.name) / \(meta.styleRaw) / 已填 \(meta.filled) 格")
        }
        return lines.joined(separator: "\n")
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
