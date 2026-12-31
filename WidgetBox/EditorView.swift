import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct EditorView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var catalog: AppCatalog
    @State var config: WidgetSetConfig
    @State private var previewMode: BackgroundMode = .transparent
    @State private var showMultiPicker = false
    @State private var replaceIndex: Int?
    @State private var editSlotIndex: Int?
    @State private var backgroundPhoto: PhotosPickerItem?
    @State private var slotPhoto: PhotosPickerItem?
    @State private var showSlotFileImporter = false
    @State private var showSlotPhotoPicker = false
    @State private var showSlotIconOptions = false
    @State private var centerPhoto: PhotosPickerItem?
    @State private var showCenterPhotoPicker = false
    @State private var showCenterFileImporter = false
    @State private var showCenterOptions = false
    /// Orbit / dot-ring preview angle from drag-to-spin (editor only;
    /// the desktop ring turns by itself and taps advance one slot).
    @State private var previewAngle: Double = 0
    @State private var lastDragAngle: Double? = nil
    @State private var dragVelocity: Double = 0
    @State private var lastDragTime: Date? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                preview
                controls
                slotList
            }
            .padding()
        }
        .navigationTitle(config.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("保存") {
                    state.update(config)
                    state.showToast("已保存到组件库，桌面小组件会自动更新")
                }
                .fontWeight(.semibold)
            }
        }
        .onChange(of: config) { _, newValue in
            state.update(newValue)
        }
        .onAppear { refreshSlotsFromCatalog() }
        .onChange(of: catalog.iconVersion) { _, _ in refreshSlotsFromCatalog() }
        .sheet(isPresented: $showMultiPicker) {
            AppPickerView(multiSelect: true, maxCount: config.slotCount) { entries in
                config.slots = Array(repeating: nil, count: 16)
                for (index, entry) in entries.prefix(config.slotCount).enumerated() {
                    config.slots[index] = catalog.slot(from: entry)
                }
            }
            .environmentObject(catalog)
        }
        .sheet(item: Binding(
            get: { replaceIndex.map { IdentifiedIndex(value: $0) } },
            set: { replaceIndex = $0?.value })) { identified in
            AppPickerView(multiSelect: false) { entry in
                config.slots[identified.value] = catalog.slot(from: entry)
            }
            .environmentObject(catalog)
        }
        .sheet(item: Binding(
            get: { editSlotIndex.map { IdentifiedIndex(value: $0) } },
            set: { editSlotIndex = $0?.value })) { identified in
            slotEditor(index: identified.value)
        }
        .onChange(of: centerPhoto) { _, item in
            Task {
                if let data = try? await item?.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    config.centerImageData = ImageHelpers.resizedPNGData(image, maxSide: 900)
                }
            }
        }
        .photosPicker(isPresented: $showCenterPhotoPicker,
                      selection: $centerPhoto, matching: .images)
        .fileImporter(isPresented: $showCenterFileImporter,
                      allowedContentTypes: [.image, .png, .jpeg, .heic, .heif, .gif, .tiff, .bmp, .webP, .data]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                config.centerImageData = ImageHelpers.resizedPNGData(image, maxSide: 900)
            }
        }
        .confirmationDialog("中间图片", isPresented: $showCenterOptions) {
            Button("从相册换") { showCenterPhotoPicker = true }
            Button("从文件换") { showCenterFileImporter = true }
            if config.centerImageData != nil {
                Button("去掉中间图片", role: .destructive) {
                    config.centerImageData = nil
                }
            }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: backgroundPhoto) { _, item in
            Task {
                if let data = try? await item?.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    config.backgroundImageData = ImageHelpers.resizedPNGData(image, maxSide: 900)
                    config.useSolidColor = false
                }
            }
        }
    }

    /// After store lookup fills names/icons in, update saved slots that
    /// still carry a bundle-ID name or a letter placeholder.
    private func refreshSlotsFromCatalog() {
        var changed = false
        for index in config.slots.indices {
            guard let slot = config.slots[index] else { continue }
            let refreshed = catalog.refreshedSlot(slot)
            if refreshed != slot {
                config.slots[index] = refreshed
                changed = true
            }
        }
        _ = changed
    }

    private var preview: some View {
        VStack(spacing: 10) {
            Picker("预览背景", selection: $previewMode) {
                ForEach(BackgroundMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            GeometryReader { geo in
                ZStack {
                    // Simulated wallpaper behind the preview only; the widget
                    // itself draws no background in transparent mode.
                    LinearGradient(colors: [Color(hex: "#E9EEF4"), Color(hex: "#D8E4EE"), Color(hex: "#F3E8EE")],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LauncherGridView(config: config, mode: previewMode,
                                         showEmptyPlaceholders: true,
                                         onTapSlot: { index in
                                             if config.slots[index] != nil {
                                                 editSlotIndex = index
                                             } else {
                                                 replaceIndex = index
                                             }
                                         },
                                         date: context.date,
                                         previewOrbitAngle: previewAngle,
                                         onTapCenter: {
                                             showCenterOptions = true
                                         })
                    }
                    .padding(10)
                }
                .gesture(spinGesture(center: CGPoint(x: geo.size.width / 2,
                                                      y: geo.size.height / 2)),
                         including: (config.style == .orbit || config.style == .dotRing)
                            ? .all : .subviews)
            }
            .aspectRatio(config.style.isWide ? 2.14 : 1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1))

            Text(previewHint)
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    showMultiPicker = true
                } label: {
                    Label("勾选添加", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button(role: .destructive) {
                    config.slots = Array(repeating: nil, count: 16)
                } label: {
                    Label("清空", systemImage: "trash")
                }
                .buttonStyle(.bordered)
            }
            Text("已填 \(config.filledInStyle)/\(config.slotCount) 格")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var previewHint: String {
        switch config.style {
        case .orbit:
            return "点图标可更换图片/换 App，点中间照片换图；按住环滑动可以甩着转。桌面上环会自己慢慢转，点中间照片转一格（桌面小组件系统不给滑动手势）。"
        case .clock:
            return "指针和系统时间同步，桌面上会自己走。点图标可更换图片/换 App，中间图片在下方更换。"
        case .dotRing:
            return "点图标可更换图片/换 App，点中间图片换图；按住滑动可以甩着转，桌面上点中间图片转一格。"
        case .grid:
            return "预览底色是模拟壁纸；真透明模式下小组件本身没有背景，换壁纸、挪位置都照样透明。点图标可更换图片/换 App，点空格添加。"
        }
    }

    /// Drag around the center to spin the orbit / dot ring in the
    /// preview, with a flick on release. Other styles ignore it.
    private func spinGesture(center: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard config.style == .orbit || config.style == .dotRing else { return }
                let angle = Double(atan2(value.location.y - center.y,
                                         value.location.x - center.x)) * 180 / .pi
                if let last = lastDragAngle {
                    var delta = angle - last
                    if delta > 180 { delta -= 360 }
                    if delta < -180 { delta += 360 }
                    previewAngle += delta
                    if let lastTime = lastDragTime {
                        let dt = max(value.time.timeIntervalSince(lastTime), 0.001)
                        dragVelocity = delta / dt
                    }
                }
                lastDragAngle = angle
                lastDragTime = value.time
            }
            .onEnded { _ in
                lastDragAngle = nil
                lastDragTime = nil
                guard config.style == .orbit || config.style == .dotRing else { return }
                let fling = max(-720, min(720, dragVelocity * 0.35))
                if abs(fling) > 20 {
                    withAnimation(.easeOut(duration: 1.1)) {
                        previewAngle += fling
                    }
                }
                dragVelocity = 0
            }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("样式").font(.headline)
            TextField("组件名称", text: $config.name)
                .textFieldStyle(.roundedBorder)

            Text("组件样式").font(.subheadline).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(WidgetStyleKind.allCases) { style in
                        Button {
                            config.style = style
                            if style == .orbit || style == .clock || style == .dotRing {
                                config.shape = .circle
                            }
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: style.systemImage)
                                    .font(.system(size: 22))
                                    .frame(width: 40, height: 40)
                                Text(style.rawValue).font(.caption2)
                            }
                            .padding(6)
                            .background(config.style == style
                                        ? Color.accentColor.opacity(0.12) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 12))
                            .foregroundStyle(config.style == style
                                             ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if config.style == .orbit {
                HStack {
                    Text("转动速度")
                    Slider(value: $config.rotationSpeed, in: 0...1)
                    Text(config.rotationSpeed <= 0.01 ? "停"
                         : "\(Int(config.orbitPeriod ?? 0))秒/圈")
                        .monospacedDigit()
                        .font(.footnote)
                }
                Text("转得越快点图标越容易点偏；桌面上点中间照片可以手动转一格。")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            if config.style.hasCenterImage {
                HStack {
                    Text(config.style == .clock ? "表盘中间图片" : "中间图片")
                    Spacer()
                    Button("从相册换") { showCenterPhotoPicker = true }
                    Button("从文件换") { showCenterFileImporter = true }
                    if config.centerImageData != nil {
                        Button("去掉", role: .destructive) {
                            config.centerImageData = nil
                        }
                    }
                }
                .font(.subheadline)
            }

            Text("图标形状").font(.subheadline).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(IconShapeKind.allCases) { shape in
                        Button {
                            config.shape = shape
                        } label: {
                            VStack(spacing: 4) {
                                IconShape(kind: shape)
                                    .fill(config.shape == shape ? Color.accentColor : Color.secondary.opacity(0.35))
                                    .frame(width: 40, height: 40)
                                Text(shape.rawValue).font(.caption2)
                            }
                            .padding(6)
                            .background(config.shape == shape ? Color.accentColor.opacity(0.12) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            colorRow(title: "形状底色", hex: $config.shapeColorHex)
            HStack {
                Text("图标大小")
                Slider(value: $config.iconScale, in: 0.4...0.8)
                Text("\(Int(config.iconScale * 100))%").monospacedDigit()
            }
            Toggle("显示 App 名字", isOn: $config.showNames)
            if config.showNames || config.style == .clock {
                colorRow(title: config.style == .clock ? "指针/刻度颜色" : "名字颜色",
                         hex: $config.nameColorHex)
            }
            if config.showNames {
                HStack {
                    Text("名字大小")
                    Slider(value: $config.nameFontSize, in: 9...16, step: 0.5)
                    Text(String(format: "%.0f", config.nameFontSize)).monospacedDigit()
                }
                Toggle("名字加粗", isOn: $config.nameBold)
            }

            Divider()
            Text("彩色背景（彩色入口用）").font(.subheadline).foregroundStyle(.secondary)
            Toggle("用纯色背景", isOn: $config.useSolidColor)
            if config.useSolidColor {
                colorRow(title: "背景颜色", hex: $config.solidColorHex)
            } else {
                colorRow(title: "渐变起始", hex: $config.gradientStartHex)
                colorRow(title: "渐变结束", hex: $config.gradientEndHex)
            }
            HStack {
                PhotosPicker(selection: $backgroundPhoto, matching: .images) {
                    Label(config.backgroundImageData == nil ? "上传背景图" : "更换背景图",
                          systemImage: "photo")
                }
                if config.backgroundImageData != nil {
                    Button("去掉背景图", role: .destructive) {
                        config.backgroundImageData = nil
                    }
                }
            }
            HStack {
                Text("圆角")
                Slider(value: $config.cornerRadius, in: 0...44, step: 1)
                Text("\(Int(config.cornerRadius))").monospacedDigit()
            }
        }
        .padding()
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
    }

    private func colorRow(title: String, hex: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            ForEach(["#111111", "#FFFFFF", "#FF6B6B", "#FFB84D", "#4D96FF", "#6BCB77", "#9B5DE5", "#F15BB5"], id: \.self) { preset in
                Button {
                    hex.wrappedValue = preset
                } label: {
                    Circle()
                        .fill(Color(hex: preset))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().stroke(
                            hex.wrappedValue == preset ? Color.accentColor : Color.secondary.opacity(0.3),
                            lineWidth: hex.wrappedValue == preset ? 2.5 : 1))
                }
                .buttonStyle(.plain)
            }
            ColorPicker("", selection: Binding(
                get: { Color(hex: hex.wrappedValue) },
                set: { hex.wrappedValue = $0.hexString }))
                .labelsHidden()
        }
    }

    private var slotList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("格子顺序（长按拖动排序）").font(.headline)
            List {
                ForEach(0..<config.slotCount, id: \.self) { index in
                    HStack(spacing: 10) {
                        Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit()
                        if let slot = config.slots[index] {
                            if let data = slot.iconData, let image = UIImage(data: data) {
                                Image(uiImage: image)
                                    .resizable().scaledToFit()
                                    .frame(width: 32, height: 32)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            VStack(alignment: .leading) {
                                Text(slot.name).lineLimit(1)
                                Text(slot.bundleID).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        } else {
                            Text("空").foregroundStyle(.secondary)
                        }
                        Spacer()
                        if config.slots[index] != nil {
                            Button("编辑") { editSlotIndex = index }
                                .font(.footnote)
                            Button(role: .destructive) {
                                config.slots[index] = nil
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                        }
                    }
                }
                .onMove { source, destination in
                    var visible = Array(config.slots.prefix(config.slotCount))
                    visible.move(fromOffsets: source, toOffset: destination)
                    config.slots.replaceSubrange(0..<config.slotCount, with: visible)
                }
            }
            .frame(height: CGFloat(config.slotCount) * 52 + 20)
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
        }
    }

    /// Tapping a filled icon opens this sheet (like the reference
    /// video): current icon + app name at the top, a prominent
    /// 「更换图片」 button right there, then rename / change app /
    /// restore. The replace-image entry must be the first thing seen,
    /// not buried in the slot list.
    private func slotEditor(index: Int) -> some View {
        NavigationStack {
            Form {
                if let slot = config.slots[index] {
                    Section {
                        HStack(spacing: 14) {
                            if let data = slot.iconData, let image = UIImage(data: data) {
                                Image(uiImage: image)
                                    .resizable().scaledToFit()
                                    .frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 13,
                                                                style: .continuous))
                            } else {
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(Color.secondary.opacity(0.2))
                                    .frame(width: 56, height: 56)
                                    .overlay(Text(String(slot.name.prefix(1)))
                                        .font(.title2.bold()))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("当前图标").font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(slot.name).font(.headline).lineLimit(1)
                                Text(slot.bundleID).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button {
                                showSlotIconOptions = true
                            } label: {
                                Label("更换图片", systemImage: "photo")
                                    .font(.subheadline.bold())
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 4)
                        if slot.customIcon {
                            Button("恢复原图标") {
                                catalog.removeCustomIcon(for: slot.bundleID)
                                if let entry = catalog.entries.first(where: { $0.bundleID == slot.bundleID }) {
                                    config.slots[index]?.iconData =
                                        ImageHelpers.resizedPNGData(catalog.icon(for: entry))
                                }
                                config.slots[index]?.customIcon = false
                            }
                        }
                        Text("透明 PNG 原样保留，不加底、不裁圆；换好的图标会记住，下次勾选这个 App 自动用。透明图标建议把图标形状选「无形状」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section("改名") {
                        TextField("显示名称", text: Binding(
                            get: { config.slots[index]?.name ?? "" },
                            set: { config.slots[index]?.name = $0 }))
                    }
                    Section {
                        Button {
                            editSlotIndex = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                replaceIndex = index
                            }
                        } label: {
                            Label("更换 App", systemImage: "arrow.left.arrow.right")
                        }
                        Button("测试打开这个 App") {
                            let result = PrivateLaunch.open(bundleID: slot.bundleID,
                                                            name: slot.name,
                                                            urlScheme: slot.urlScheme)
                            state.showToast(result.method)
                        }
                        Button("清空这个格子", role: .destructive) {
                            config.slots[index] = nil
                            editSlotIndex = nil
                        }
                    }
                } else {
                    Text("这个格子是空的")
                }
            }
            .navigationTitle("编辑图标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { editSlotIndex = nil }
                }
            }
            .confirmationDialog("更换图片", isPresented: $showSlotIconOptions,
                                titleVisibility: .visible) {
                Button("从相册选取") { showSlotPhotoPicker = true }
                Button("从文件选取") { showSlotFileImporter = true }
                Button("取消", role: .cancel) {}
            }
            .photosPicker(isPresented: $showSlotPhotoPicker,
                          selection: $slotPhoto, matching: .images)
            .onChange(of: slotPhoto) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        applySlotIcon(image, index: index)
                    }
                }
            }
            .fileImporter(isPresented: $showSlotFileImporter,
                          allowedContentTypes: [.image, .png, .jpeg, .heic, .heif, .gif, .tiff, .bmp, .webP, .data]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url),
                   let image = UIImage(data: data) {
                    applySlotIcon(image, index: index)
                }
            }
        }
    }

    /// Replace one slot's icon and remember it for that app, so the
    /// catalog list and future picks use the same (transparent) icon.
    private func applySlotIcon(_ image: UIImage, index: Int) {
        config.slots[index]?.iconData = ImageHelpers.resizedPNGData(image, maxSide: 512)
        config.slots[index]?.customIcon = true
        if let bundleID = config.slots[index]?.bundleID, !bundleID.isEmpty {
            catalog.setCustomIcon(image, for: bundleID)
        }
    }
}

struct IdentifiedIndex: Identifiable {
    var value: Int
    var id: Int { value }
}
