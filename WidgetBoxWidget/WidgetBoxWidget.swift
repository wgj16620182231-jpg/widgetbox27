import SwiftUI
import WidgetKit

struct LauncherEntry: TimelineEntry {
    var date: Date
    var config: WidgetSetConfig
    var mode: BackgroundMode
}

struct LauncherProvider: AppIntentTimelineProvider {
    var mode: BackgroundMode

    func placeholder(in context: Context) -> LauncherEntry {
        LauncherEntry(date: Date(), config: .sample(), mode: mode)
    }

    func snapshot(for configuration: SelectSetIntent, in context: Context) async -> LauncherEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: SelectSetIntent, in context: Context) async -> Timeline<LauncherEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .never)
    }

    private func entry(for configuration: SelectSetIntent) -> LauncherEntry {
        SharedStore.updateDiag { record in
            record.descriptorClassFound = DescriptorHook.descriptorClassFound()
            record.descriptorHookInstalled = DescriptorHook.hookInstalled()
            record.exportedObjectClassFound = DescriptorHook.exportedObjectClassFound()
            record.descriptorTransformCount = DescriptorHook.transformCount()
            record.descriptorLastError = DescriptorHook.lastError()
            record.lastKindSeen = DescriptorHook.lastKindSeen() ?? mode.kind
        }
        let config = SharedStore.set(withID: configuration.set?.id) ?? .sample()
        return LauncherEntry(date: Date(), config: config, mode: mode)
    }
}

struct LauncherWidgetView: View {
    var entry: LauncherEntry

    var body: some View {
        LauncherGridView(config: entry.config, mode: entry.mode, interactive: true)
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
        .description("六豆组件盒 · 真透明 4×4 图标组件。添加后下方不显示名称，长按可选择保存的组件。")
        .supportedFamilies([.systemLarge, .systemExtraLargePortrait])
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
        .description("六豆组件盒 · 玻璃模糊 4×4 图标组件。添加后下方不显示名称，长按可选择保存的组件。")
        .supportedFamilies([.systemLarge, .systemExtraLargePortrait])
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
        .description("六豆组件盒 · 彩色背景 4×4 图标组件。添加后下方不显示名称，长按可选择保存的组件。")
        .supportedFamilies([.systemLarge, .systemExtraLargePortrait])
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
