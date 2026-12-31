import Foundation
import WidgetKit

@MainActor
final class AppState: ObservableObject {
    @Published var sets: [WidgetSetConfig] = []
    @Published var saveFailed = false
    @Published var toast: String?

    init() {
        sets = SharedStore.loadSets()
        if sets.isEmpty {
            sets = [.sample()]
            // Only seed when no file exists. If a file exists but could
            // not be decoded, overwriting it would erase every saved
            // set; keep the file for recovery and show the sample.
            if !SharedStore.setsFileExists() {
                persist()
            }
        }
        // Self-heal after an app update: ask the system for fresh
        // timelines so a placeholder snapshot cannot stick.
        WidgetCenter.shared.reloadAllTimelines()
        // v1.0.1: default icon size now matches home-screen icons.
        // Migrate sets still on the v1.0.0 default (huge circles).
        if !UserDefaults.standard.bool(forKey: "iconScale.migrated.v101") {
            var changed = false
            for index in sets.indices where sets[index].iconScale == 0.82 {
                sets[index].iconScale = 0.62
                changed = true
            }
            UserDefaults.standard.set(true, forKey: "iconScale.migrated.v101")
            if changed { persist() }
        }
    }

    func persist() {
        saveFailed = !SharedStore.saveSets(sets)
        WidgetCenter.shared.reloadAllTimelines()
    }

    func update(_ config: WidgetSetConfig) {
        var config = config
        config.normalize()
        config.updatedAt = Date()
        if let index = sets.firstIndex(where: { $0.id == config.id }) {
            sets[index] = config
        } else {
            sets.append(config)
        }
        persist()
    }

    func addSet(style: WidgetStyleKind = .grid) -> WidgetSetConfig {
        var config = WidgetSetConfig.fresh(
            style: style, name: "\(style.rawValue) \(sets.count + 1)")
        sets.append(config)
        persist()
        return config
    }

    func duplicate(_ config: WidgetSetConfig) {
        var copy = config
        copy.id = UUID().uuidString
        copy.name = config.name + " 副本"
        copy.updatedAt = Date()
        sets.append(copy)
        persist()
    }

    func delete(_ config: WidgetSetConfig) {
        sets.removeAll { $0.id == config.id }
        if sets.isEmpty { sets = [.sample()] }
        persist()
    }

    func showToast(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if toast == message { toast = nil }
        }
    }
}
