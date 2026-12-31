import SwiftUI
import WidgetKit

struct LauncherEntry: TimelineEntry {
    var date: Date
    var config: WidgetSetConfig
    var mode: BackgroundMode
    var orbitStep: Int = 0
}

struct LauncherProvider: AppIntentTimelineProvider {
    var mode: BackgroundMode

    func placeholder(in context: Context) -> LauncherEntry {
        // Real most-recent set, not the sample: if the system ever has
        // to show this entry it should look like the user's widget.
        LauncherEntry(date: Date(), config: SharedStore.renderableSet(withID: nil), mode: mode)
    }

    func snapshot(for configuration: SelectSetIntent, in context: Context) async -> LauncherEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: SelectSetIntent, in context: Context) async -> Timeline<LauncherEntry> {
        let first = entry(for: configuration)
        let style = first.config.style
        // Clock hands and the orbit ring normally turn continuously via
        // the private clock-hand effect, so one entry is enough. If the
        // effect cannot be built on this iOS, fall back to per-minute
        // entries: hands stay accurate and the ring steps around.
        let needsMotion = style == .clock || style == .orbit
        if needsMotion && !ClockHand.effectAvailable() {
            let now = Date()
            let start = Calendar.current.dateInterval(of: .minute, for: now)?.start ?? now
            var entries: [LauncherEntry] = []
            for minute in 0..<45 {
                var entry = first
                entry.date = start.addingTimeInterval(Double(minute) * 60)
                entries.append(entry)
            }
            let reload = start.addingTimeInterval(45 * 60)
            return Timeline(entries: entries, policy: .after(reload))
        }
        if needsMotion {
            // Refresh occasionally so the center-tap step and any saved
            // changes land even if a reload is missed.
            return Timeline(entries: [first],
                            policy: .after(Date().addingTimeInterval(3600)))
        }
        // Never .never: after an app update the system must be able to
        // re-request a timeline, otherwise a stale/placeholder snapshot
        // can stick on the home screen indefinitely.
        return Timeline(entries: [first],
                        policy: .after(Date().addingTimeInterval(900)))
    }

    private func entry(for configuration: SelectSetIntent) -> LauncherEntry {
        // Always renderable, whatever the shared file contains.
        let config = SharedStore.renderableSet(withID: configuration.set?.id)
        // One cheap diagnostics write (container/groups are cached).
        SharedStore.updateDiag { record in
            record.descriptorClassFound = DescriptorHook.descriptorClassFound()
            record.descriptorHookInstalled = DescriptorHook.hookInstalled()
            record.exportedObjectClassFound = DescriptorHook.exportedObjectClassFound()
            record.descriptorTransformCount = DescriptorHook.transformCount()
            record.descriptorLastError = DescriptorHook.lastError()
            record.lastKindSeen = DescriptorHook.lastKindSeen() ?? mode.kind
            record.clockEffectAvailable = ClockHand.effectAvailable()
            record.lastSetName = config.name
            record.lastSetStyle = config.style.rawValue
        }
        return LauncherEntry(date: Date(), config: config, mode: mode,
                             orbitStep: SharedStore.orbitStep(forSet: config.id))
    }
}

struct LauncherWidgetView: View {
    var entry: LauncherEntry

    var body: some View {
        LauncherGridView(config: entry.config, mode: entry.mode, interactive: true,
                         date: entry.date, orbitStep: entry.orbitStep)
            .containerBackground(for: .widget) {
                switch entry.mode {
                case .transparent, .glass:
                    Color.clear
                case .color:
                    if entry.config.useSolidColor {
                        Color(hex: entry.config.solidColorHex)
                    } else {
                        LinearGradient(
                            colors: [Color(hex: entry.config.gradientStartHex),
                                     Color(hex: entry.config.gradientEndHex)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
            }
    }
}

// The configuration display name is a braille blank (U+2800) on purpose:
// the system prints it under the widget on the home screen, and the user
// wants no label there. A zero-width space was trimmed/ignored in v1.0.0
// and the system fell back to the host app name, so the host app display
// name is blank too. The gallery distinguishes the three kinds through
// their descriptions.
struct TransparentLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKindID.transparent,
                               intent: SelectSetIntent.self,
                               provider: LauncherProvider(mode: .transparent)) { entry in
            LauncherWidgetView(entry: entry)
        }
        .configurationDisplayName("\u{2800}")
        .description("六豆组件盒 · 真透明图标组件（4×4/轨道环/钟表/彩点环）。添加后下方不显示名称，长按选择保存的组件决定样式。")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLargePortrait])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}

struct GlassLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKindID.glass,
                               intent: SelectSetIntent.self,
                               provider: LauncherProvider(mode: .glass)) { entry in
            LauncherWidgetView(entry: entry)
        }
        .configurationDisplayName("\u{2800}")
        .description("六豆组件盒 · 玻璃模糊图标组件。添加后下方不显示名称，长按选择保存的组件决定样式。")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLargePortrait])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(true)
    }
}

struct ColorLauncherWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKindID.color,
                               intent: SelectSetIntent.self,
                               provider: LauncherProvider(mode: .color)) { entry in
            LauncherWidgetView(entry: entry)
        }
        .configurationDisplayName("\u{2800}")
        .description("六豆组件盒 · 彩色背景图标组件。添加后下方不显示名称，长按选择保存的组件决定样式。")
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLargePortrait])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

@main
struct WidgetBoxWidgetBundle: WidgetBundle {
    var body: some Widget {
        TransparentLauncherWidget()
        GlassLauncherWidget()
        ColorLauncherWidget()
    }
}
