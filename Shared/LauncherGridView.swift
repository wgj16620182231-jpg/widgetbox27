import SwiftUI
import WidgetKit

/// The one rendering pipeline used by BOTH the in-app editor preview and
/// the home-screen widget, so what the user sees while editing is what
/// lands on the desktop.
struct LauncherGridView: View {
    var config: WidgetSetConfig
    var mode: BackgroundMode
    /// true inside the widget (cells are AppIntent buttons),
    /// false in the editor (cells report taps through onTapSlot).
    var interactive: Bool = false
    var showEmptyPlaceholders: Bool = false
    var onTapSlot: ((Int) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background
                grid(size: geo.size)
            }
        }
    }

    @ViewBuilder
    private var background: some View {
        switch mode {
        case .transparent:
            Color.clear
        case .glass:
            RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                )
        case .color:
            if let data = config.backgroundImageData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous))
            } else if config.useSolidColor {
                RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous)
                    .fill(Color(hex: config.solidColorHex))
            } else {
                RoundedRectangle(cornerRadius: config.cornerRadius, style: .continuous)
                    .fill(LinearGradient(
                        colors: [Color(hex: config.gradientStartHex), Color(hex: config.gradientEndHex)],
                        startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
    }

    /// Fixed 4x4 geometry (v1.0.2): every cell gets a fixed frame derived
    /// only from the widget size. Icon scale only changes the icon inside
    /// its fixed box (centered, so its center never moves), and hiding
    /// names keeps the name area's height reserved. The whole grid can
    /// therefore never shrink inward or shift up when styles change.
    private struct GridMetrics {
        var padding: CGFloat
        var spacingX: CGFloat
        var spacingY: CGFloat
        var cellWidth: CGFloat
        var cellHeight: CGFloat
        var iconBoxHeight: CGFloat
        var nameHeight: CGFloat

        init(size: CGSize) {
            padding = size.width * 0.03
            spacingX = size.width * 0.02
            spacingY = size.height * 0.01
            cellWidth = (size.width - padding * 2 - spacingX * 3) / 4
            cellHeight = (size.height - padding * 2 - spacingY * 3) / 4
            nameHeight = max(18, min(cellHeight * 0.26, 24))
            iconBoxHeight = min(cellHeight - nameHeight - 3, cellWidth * 0.9)
        }

        /// Center of the icon in cell (row, col); depends only on the
        /// widget size, never on iconScale or showNames.
        func iconCenter(row: Int, col: Int) -> CGPoint {
            CGPoint(x: padding + CGFloat(col) * (cellWidth + spacingX) + cellWidth / 2,
                    y: padding + CGFloat(row) * (cellHeight + spacingY)
                        + (cellHeight - iconBoxHeight - 3 - nameHeight) / 2
                        + iconBoxHeight / 2)
        }
    }

    private func grid(size: CGSize) -> some View {
        let metrics = GridMetrics(size: size)
        return VStack(spacing: metrics.spacingY) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: metrics.spacingX) {
                    ForEach(0..<4, id: \.self) { col in
                        cell(index: row * 4 + col, metrics: metrics)
                    }
                }
            }
        }
        .padding(metrics.padding)
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func cell(index: Int, metrics: GridMetrics) -> some View {
        let slot = index < config.slots.count ? config.slots[index] : nil
        if interactive, let slot {
            Button(intent: OpenAppIntent(bundleID: slot.bundleID, appName: slot.name, urlScheme: slot.urlScheme)) {
                cellContent(slot: slot, metrics: metrics)
            }
            .buttonStyle(.plain)
        } else if let onTapSlot {
            Button {
                onTapSlot(index)
            } label: {
                cellContent(slot: slot, metrics: metrics)
            }
            .buttonStyle(.plain)
        } else {
            cellContent(slot: slot, metrics: metrics)
        }
    }

    private func cellContent(slot: SlotItem?, metrics: GridMetrics) -> some View {
        // Icon size is capped by its fixed box; the box (and thus the
        // icon center) is the same at every scale.
        let iconSize = min(metrics.cellWidth * CGFloat(config.iconScale),
                           metrics.iconBoxHeight)
        return VStack(spacing: 3) {
            ZStack {
                if let slot {
                    iconView(slot: slot, size: iconSize)
                } else if showEmptyPlaceholders {
                    RoundedRectangle(cornerRadius: iconSize * 0.24, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                        .foregroundStyle(Color.secondary.opacity(0.6))
                        .frame(width: iconSize, height: iconSize)
                        .overlay(Image(systemName: "plus").foregroundStyle(.secondary))
                } else {
                    Color.clear.frame(width: iconSize, height: iconSize)
                }
            }
            .frame(width: metrics.cellWidth, height: metrics.iconBoxHeight)
            // Name area always reserves its height; hiding names only
            // makes the text invisible, nothing moves.
            Text(slot?.name ?? " ")
                .font(.system(size: config.nameFontSize, weight: config.nameBold ? .semibold : .regular))
                .foregroundStyle(Color(hex: config.nameColorHex))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .shadow(color: mode == .transparent ? Color.white.opacity(0.35) : .clear, radius: 2)
                .frame(width: metrics.cellWidth, height: metrics.nameHeight)
                .opacity(config.showNames ? 1 : 0)
        }
        .frame(width: metrics.cellWidth, height: metrics.cellHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func iconView(slot: SlotItem, size: CGFloat) -> some View {
        let image = slot.iconData.flatMap { UIImage(data: $0) }
        if config.shape == .none {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
            } else {
                placeholderTile(name: slot.name, size: size)
            }
        } else {
            ZStack {
                IconShape(kind: config.shape)
                    .fill(Color(hex: config.shapeColorHex))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(IconShape(kind: config.shape))
                } else {
                    Text(String(slot.name.prefix(1)))
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.primary)
                }
            }
            .frame(width: size, height: size)
        }
    }

    private func placeholderTile(name: String, size: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(Color.gray.opacity(0.35))
            .frame(width: size, height: size)
            .overlay(
                Text(String(name.prefix(1)))
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}
