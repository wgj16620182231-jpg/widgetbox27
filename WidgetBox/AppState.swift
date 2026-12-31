import Foundation
import WidgetKit

@MainActor
final class AppState: ObservableObject {
    @Published var sets: [WidgetSetConfig] = []
    @Published var saveFailed = false
    @Published var toast: String?

    private var persistWorkItem: DispatchWorkItem?

    init() {
        sets = SharedStore.loadSets()
        if sets.isEmpty && SharedStore.setsFileExists() {
            // File exists but nothing decoded: back it up before any
            // later save can overwrite the only copy.
            SharedStore.backupSetsFile()
        }
        if sets.isEmpty {
            sets = [.sample()]
            // Only seed when no file exists. If a file exists but could
            // not be decoded, overwriting it would erase every saved
            // set; keep the file for recovery and show the sample.
            if !SharedStore.setsFileExists() {
                persist()
            }
        }
        // Slim oversized stored images once: multi-megabyte icon /
        // photo data in the sets JSON can get the widget extension
        // killed on decode (redacted placeholder on the home screen).
        if slimStoredImages() {
            SharedStore.backupSetsFile()
            _ = SharedStore.saveSets(sets)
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

    /// Immediate write + timeline reload (explicit save, add, delete).
    func persist() {
        persistWorkItem?.cancel()
        persistWorkItem = nil
        saveFailed = !SharedStore.saveSets(sets)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Debounced write for continuous editing (sliders, typing).
    /// Writing a large JSON and reloading all timelines on every
    /// tick exhausts the widget reload budget, after which the
    /// system stops updating the home-screen widgets.
    private func persistDebounced() {
        persistWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.saveFailed = !SharedStore.saveSets(self.sets)
            WidgetCenter.shared.reloadAllTimelines()
        }
        persistWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func slimStoredImages() -> Bool {
        var changed = false
        for setIndex in sets.indices {
            for slotIndex in sets[setIndex].slots.indices {
                if let data = sets[setIndex].slots[slotIndex]?.iconData {
                    let slim = ImageHelpers.slimmedIconData(data)
                    if slim.count != data.count {
                        sets[setIndex].slots[slotIndex]?.iconData = slim
                        changed = true
                    }
                }
            }
            if let data = sets[setIndex].centerImageData {
                let slim = ImageHelpers.slimmedPhotoData(data)
                if slim.count != data.count {
                    sets[setIndex].centerImageData = slim
                    changed = true
                }
            }
            if let data = sets[setIndex].backgroundImageData {
                let slim = ImageHelpers.slimmedPhotoData(data)
                if slim.count != data.count {
                    sets[setIndex].backgroundImageData = slim
                    changed = true
                }
            }
        }
        return changed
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
        persistDebounced()
    }

    /// Explicit save from the editor's 保存 button: write now.
    func updateNow(_ config: WidgetSetConfig) {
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
