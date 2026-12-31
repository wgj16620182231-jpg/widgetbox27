import SwiftUI
import WidgetKit

/// One app icon, rendered the same in the editor preview and on the
/// home screen. Transparent custom icons keep their alpha when the
/// shape is "none" (fit, no backing, no crop).
struct SlotIconView: View {
    var slot: SlotItem
    var size: CGFloat
    var shape: IconShapeKind
    var shapeColorHex: String
    /// Group styles clip with an adjustable corner radius instead.
    var cornerRadius: Double? = nil

    var body: some View {
        let image = slot.iconData.flatMap { UIImage(data: $0) }
        Group {
            if let image {
                if shape == .none && cornerRadius == nil {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: size, height: size)
                } else if shape == .none || shape == .rounded {
                    Image(uiImage: image)
                        .resizable()
                        .widgetAccentedRenderingMode(.fullColor)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(
                            cornerRadius: cornerRadius ?? Double(size) * 0.24,
                            style: .continuous))
                } else {
                    ZStack {
                        IconShape(kind: shape).fill(Color(hex: shapeColorHex))
                        Image(uiImage: image)
                            .resizable()
                            .widgetAccentedRenderingMode(.fullColor)
                            .aspectRatio(contentMode: .fill)
                            .frame(width: size, height: size)
                            .clipShape(IconShape(kind: shape))
                    }
                    .frame(width: size, height: size)
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
    }

    private var placeholder: some View {
        var hash = 0
        for scalar in slot.bundleID.unicodeScalars {
            hash = (hash &* 31 &+ Int(scalar.value)) & 0xFFFFFF
        }
        let color = Color(hue: Double(hash % 360) / 360, saturation: 0.45, brightness: 0.78)
        return ZStack {
            if shape == .none || shape == .rounded {
                RoundedRectangle(cornerRadius: cornerRadius ?? Double(size) * 0.24,
                                 style: .continuous)
                    .fill(color)
            } else {
                IconShape(kind: shape).fill(color)
            }
            Text(String(slot.name.prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

/// The five v1.1.0 styles. Same rendering code for the editor preview
/// and the home-screen widget; `interactive` switches cells between
/// AppIntent buttons (desktop) and tap callbacks (editor).
struct StyleRootView: View {
    var config: WidgetSetConfig
    var mode: BackgroundMode
    var interactive: Bool = false
    var showEmptyPlaceholders: Bool = false
    var date: Date = Date()
    var orbitStep: Int = 0
    var previewOrbitAngle: Double? = nil
    var onTapSlot: ((Int) -> Void)? = nil
    var onTapCenter: (() -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack {
                WidgetBackgroundView(config: config, mode: mode)
                content(size: geo.size)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        switch config.style {
        case .orbit:
            orbit(size: size)
        case .clock:
            clock(size: size)
        case .group4:
            groupFour(size: size)
        case .group3:
            groupThree(size: size)
        case .dotRing:
            dotRing(size: size)
        case .grid:
            EmptyView()
        }
    }

    /// Icon-size slider (tuned for the grid at 0.62) as a factor.
    private var iconFactor: CGFloat {
        CGFloat(min(max(config.iconScale / 0.62, 0.72), 1.22))
    }

    // MARK: - Shared pieces

    @ViewBuilder
    private func slotButton(index: Int, size: CGFloat, cornerRadius: Double? = nil) -> some View {
        let slot = index < config.slots.count ? config.slots[index] : nil
        if interactive, let slot {
            Button(intent: OpenAppIntent(bundleID: slot.bundleID,
                                         appName: slot.name,
                                         urlScheme: slot.urlScheme)) {
                slotContent(slot: slot, size: size, cornerRadius: cornerRadius)
            }
            .buttonStyle(.plain)
        } else if let onTapSlot {
            Button {
                onTapSlot(index)
            } label: {
                slotContent(slot: slot, size: size, cornerRadius: cornerRadius)
            }
            .buttonStyle(.plain)
        } else {
            slotContent(slot: slot, size: size, cornerRadius: cornerRadius)
        }
    }

    @ViewBuilder
    private func slotContent(slot: SlotItem?, size: CGFloat, cornerRadius: Double?) -> some View {
        if let slot {
            SlotIconView(slot: slot, size: size, shape: config.shape,
                         shapeColorHex: config.shapeColorHex,
                         cornerRadius: cornerRadius)
        } else if showEmptyPlaceholders {
            Circle()
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                .foregroundStyle(Color.secondary.opacity(0.6))
                .frame(width: size, height: size)
                .overlay(Image(systemName: "plus")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary))
        } else {
            Color.clear.frame(width: size, height: size)
        }
    }

    /// Center photo (orbit / dot ring) or dial face (clock). Tapping it
    /// on the desktop advances the ring one slot (widgets get no swipe
    /// gesture); in the editor it opens the photo picker.
    @ViewBuilder
    private func centerButton(diameter: CGFloat, placeholderSymbol: String) -> some View {
        let photo = centerPhoto(diameter: diameter, placeholderSymbol: placeholderSymbol)
        if interactive {
            Button(intent: RotateOrbitIntent(setID: config.id)) { photo }
                .buttonStyle(.plain)
        } else if let onTapCenter {
            Button { onTapCenter() } label: { photo }
                .buttonStyle(.plain)
        } else {
            photo
        }
    }

    @ViewBuilder
    private func centerPhoto(diameter: CGFloat, placeholderSymbol: String) -> some View {
        if let data = config.centerImageData, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .widgetAccentedRenderingMode(.fullColor)
                .aspectRatio(contentMode: .fill)
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
        } else {
            Circle()
                .fill(LinearGradient(colors: [Color(hex: "#F6D8E8"), Color(hex: "#B8D8F0"),
                                              Color(hex: "#C8ECD8")],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: diameter, height: diameter)
                .overlay(
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: diameter * 0.3, weight: .light))
                        .foregroundStyle(.white.opacity(0.9)))
        }
    }

    private func polar(radius: CGFloat, angleDegrees: Double) -> CGSize {
        let radians = angleDegrees * .pi / 180
        return CGSize(width: cos(radians) * radius, height: sin(radians) * radius)
    }

    // MARK: - Orbit photo ring

    private func orbit(size: CGSize) -> some View {
        let side = min(size.width, size.height)
        let radius = side * 0.395
        let iconSize = side * 0.128 * iconFactor
        let ring = ZStack {
            ForEach(0..<16, id: \.self) { index in
                slotButton(index: index, size: iconSize)
                    .offset(polar(radius: radius,
                                  angleDegrees: -90 + Double(index) * 22.5))
            }
        }
        .frame(width: side, height: side)

        return ZStack {
            rotatingRing(ring, side: side)
            centerButton(diameter: side * 0.54, placeholderSymbol: "photo")
        }
        .frame(width: size.width, height: size.height)
    }

    /// The ring turns continuously on the desktop through the private
    /// clock-hand effect (custom period = one turn). Icons ride the
    /// ring and tilt with it, exactly like the reference (its calendar
    /// icon is upside down at the bottom). In the editor the angle is
    /// driven by drag-to-spin instead.
    @ViewBuilder
    private func rotatingRing(_ ring: some View, side: CGFloat) -> some View {
        let stepAngle = Double(orbitStep) * 22.5
        if let previewOrbitAngle {
            ring.rotationEffect(.degrees(previewOrbitAngle + stepAngle))
        } else if let period = config.orbitPeriod {
            let fallback = date.timeIntervalSince1970
                .truncatingRemainder(dividingBy: period) / period * 360
            ring
                .clockHandRotating(period: .custom(period),
                                   fallbackAngle: fallback,
                                   enabled: interactive)
                .rotationEffect(.degrees(stepAngle))
        } else {
            ring.rotationEffect(.degrees(stepAngle))
        }
    }

    // MARK: - Clock dial

    private func clock(size: CGSize) -> some View {
        let side = min(size.width, size.height)
        let radius = side * 0.47
        let handColor = Color(hex: config.nameColorHex)
        return ZStack {
            // Dial disc
            Circle()
                .fill(LinearGradient(colors: [Color.white, Color(hex: "#E4EAF2")],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: radius * 2, height: radius * 2)
                .shadow(color: .black.opacity(mode == .transparent ? 0.18 : 0.10),
                        radius: side * 0.03, y: side * 0.012)
            if let data = config.centerImageData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: radius * 1.36, height: radius * 1.36)
                    .clipShape(Circle())
                    .opacity(0.92)
            }
            // Minute ticks
            ForEach(0..<60, id: \.self) { tick in
                let isHour = tick % 5 == 0
                Capsule()
                    .fill(handColor.opacity(isHour ? 0.75 : 0.4))
                    .frame(width: isHour ? 2.4 : 1.3,
                           height: radius * (isHour ? 0.075 : 0.045))
                    .offset(y: -radius * 0.90)
                    .rotationEffect(.degrees(Double(tick) * 6))
            }
            // 12 icons on the hour positions
            ForEach(0..<12, id: \.self) { index in
                slotButton(index: index, size: radius * 0.235 * iconFactor)
                    .offset(polar(radius: radius * 0.775,
                                  angleDegrees: -90 + Double(index) * 30))
            }
            // Hands, drawn pointing up; the clock-hand effect turns
            // them to the real system time on the desktop.
            hand(length: radius * 0.52, width: radius * 0.045, tail: radius * 0.10,
                 color: handColor, period: .hourHand,
                 fallbackAngle: hourAngle, side: side)
            hand(length: radius * 0.74, width: radius * 0.032, tail: radius * 0.12,
                 color: handColor, period: .minuteHand,
                 fallbackAngle: minuteAngle, side: side)
            hand(length: radius * 0.82, width: radius * 0.012, tail: radius * 0.20,
                 color: Color(hex: "#FF7A1A"), period: .secondHand,
                 fallbackAngle: secondAngle, side: side)
            Circle()
                .fill(handColor)
                .frame(width: radius * 0.055, height: radius * 0.055)
        }
        .frame(width: size.width, height: size.height)
    }

    private func hand(length: CGFloat, width: CGFloat, tail: CGFloat,
                      color: Color, period: ClockHand.Period,
                      fallbackAngle: Double, side: CGFloat) -> some View {
        Capsule()
            .fill(color)
            .frame(width: width, height: length + tail)
            .offset(y: -(length - tail) / 2)
            .frame(width: side, height: side)
            .clockHandRotating(period: period, fallbackAngle: fallbackAngle,
                               enabled: interactive)
    }

    private var timeComponents: (hour: Double, minute: Double, second: Double) {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond],
                                                    from: date)
        let second = Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1e9
        let minute = Double(parts.minute ?? 0) + second / 60
        let hour = Double((parts.hour ?? 0) % 12) + minute / 60
        return (hour, minute, second)
    }

    private var hourAngle: Double { timeComponents.hour * 30 }
    private var minuteAngle: Double { timeComponents.minute * 6 }
    private var secondAngle: Double { timeComponents.second * 6 }

    // MARK: - Group styles

    private func groupHeader(_ group: Int, fontSize: CGFloat) -> some View {
        HStack(spacing: 5) {
            Image(systemName: group < config.groupIcons.count
                  ? config.groupIcons[group] : "square.grid.2x2")
                .font(.system(size: fontSize, weight: .semibold))
            Text(group < config.groupNames.count ? config.groupNames[group] : "")
                .font(.system(size: fontSize,
                              weight: config.nameBold ? .bold : .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Color(hex: config.nameColorHex))
    }

    /// Four groups in a 2x2 arrangement, header above each row of 4.
    private func groupFour(size: CGSize) -> some View {
        let padding = size.width * 0.045
        let blockGap = size.width * 0.05
        let blockWidth = (size.width - padding * 2 - blockGap) / 2
        let iconSpacing = blockWidth * 0.045
        let iconSize = (blockWidth - iconSpacing * 3) / 4
        let headerSize = max(12, size.height * 0.055)
        return VStack(spacing: size.height * 0.05) {
            ForEach(0..<2, id: \.self) { row in
                HStack(alignment: .top, spacing: blockGap) {
                    ForEach(0..<2, id: \.self) { col in
                        let group = row * 2 + col
                        VStack(alignment: .leading, spacing: size.height * 0.025) {
                            groupHeader(group, fontSize: headerSize)
                            HStack(spacing: iconSpacing) {
                                ForEach(0..<4, id: \.self) { index in
                                    slotButton(index: group * 4 + index,
                                               size: iconSize,
                                               cornerRadius: config.iconCornerRadius)
                                }
                            }
                        }
                        .frame(width: blockWidth, alignment: .leading)
                    }
                }
            }
        }
        .padding(padding)
        .frame(width: size.width, height: size.height)
    }

    /// Three columns of 2x2 icons, group name under each column.
    private func groupThree(size: CGSize) -> some View {
        let padding = size.width * 0.04
        let columnWidth = (size.width - padding * 2) / 3
        let iconSpacing = columnWidth * 0.06
        let iconSize = min((columnWidth - iconSpacing - padding) / 2,
                           size.height * 0.30)
        let headerSize = max(12, size.height * 0.06)
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { group in
                VStack(spacing: iconSpacing) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: iconSpacing) {
                            ForEach(0..<2, id: \.self) { col in
                                slotButton(index: group * 4 + row * 2 + col,
                                           size: iconSize,
                                           cornerRadius: config.iconCornerRadius)
                            }
                        }
                    }
                    groupHeader(group, fontSize: headerSize)
                        .padding(.top, size.height * 0.015)
                }
                .frame(width: columnWidth)
                if group < 2 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: 1, height: size.height * 0.78)
                }
            }
        }
        .padding(padding)
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Rainbow dot ring

    private func dotRing(size: CGSize) -> some View {
        let side = min(size.width, size.height)
        let ring = ZStack {
            ForEach(Array(dotSpecs.enumerated()), id: \.offset) { _, dot in
                Circle()
                    .fill(Color(hue: dot.hue, saturation: 0.72, brightness: 0.96))
                    .frame(width: dot.diameter * side, height: dot.diameter * side)
                    .offset(polar(radius: dot.radius * side,
                                  angleDegrees: dot.angle))
            }
            ForEach(0..<5, id: \.self) { index in
                slotButton(index: index, size: side * 0.155 * iconFactor)
                    .offset(polar(radius: side * 0.405,
                                  angleDegrees: -54 + Double(index) * 72))
            }
        }
        .frame(width: side, height: side)

        return ZStack {
            if let previewOrbitAngle {
                ring.rotationEffect(.degrees(previewOrbitAngle))
            } else {
                ring.rotationEffect(.degrees(Double(orbitStep) * 72))
            }
            centerButton(diameter: side * 0.36, placeholderSymbol: "sparkles")
        }
        .frame(width: size.width, height: size.height)
    }

    private struct DotSpec {
        var radius: CGFloat
        var angle: Double
        var diameter: CGFloat
        var hue: Double
    }

    /// Three staggered rings of rainbow dots, deterministic jitter so
    /// preview and desktop match exactly.
    private var dotSpecs: [DotSpec] {
        var specs: [DotSpec] = []
        let rings: [(radius: CGFloat, count: Int, diameter: CGFloat)] = [
            (0.452, 52, 0.013), (0.405, 44, 0.017), (0.358, 36, 0.014)
        ]
        for (ringIndex, ring) in rings.enumerated() {
            for index in 0..<ring.count {
                let angle = Double(index) / Double(ring.count) * 360
                    + Double(ringIndex) * 4
                let jitter = sin(Double(index * 37 + ringIndex * 91) * 12.9898)
                specs.append(DotSpec(
                    radius: ring.radius + CGFloat(jitter) * 0.008,
                    angle: angle - 90,
                    diameter: ring.diameter * (1 + CGFloat(jitter) * 0.35),
                    hue: (angle / 360).truncatingRemainder(dividingBy: 1)))
            }
        }
        return specs
    }
}
