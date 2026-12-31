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
                    .padding(geo.size.width * 0.045)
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

    private func grid(size: CGSize) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: size.width * 0.02), count: 4)
        return LazyVGrid(columns: columns, spacing: size.height * 0.015) {
            ForEach(0..<16, id: \.self) { index in
                cell(index: index, cellWidth: size.width / 4.4)
            }
        }
    }

    @ViewBuilder
    private func cell(index: Int, cellWidth: CGFloat) -> some View {
        let slot = index < config.slots.count ? config.slots[index] : nil
        if interactive, let slot {
            Button(intent: OpenAppIntent(bundleID: slot.bundleID, appName: slot.name, urlScheme: slot.urlScheme)) {
                cellContent(slot: slot, cellWidth: cellWidth)
            }
            .buttonStyle(.plain)
        } else if let onTapSlot {
            Button {
                onTapSlot(index)
            } label: {
                cellContent(slot: slot, cellWidth: cellWidth)
            }
            .buttonStyle(.plain)
        } else {
            cellContent(slot: slot, cellWidth: cellWidth)
        }
    }

    private func cellContent(slot: SlotItem?, cellWidth: CGFloat) -> some View {
        let iconSize = cellWidth * CGFloat(config.iconScale)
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
            .frame(width: cellWidth, height: iconSize)
            if config.showNames {
                Text(slot?.name ?? " ")
                    .font(.system(size: config.nameFontSize, weight: config.nameBold ? .semibold : .regular))
                    .foregroundStyle(Color(hex: config.nameColorHex))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .shadow(color: mode == .transparent ? Color.white.opacity(0.35) : .clear, radius: 2)
                    .frame(width: cellWidth)
            }
        }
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
