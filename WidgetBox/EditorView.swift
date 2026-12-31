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
            AppPickerView(multiSelect: true, maxCount: 16) { entries in
                config.slots = Array(repeating: nil, count: 16)
                for (index, entry) in entries.prefix(16).enumerated() {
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

            ZStack {
                // Simulated wallpaper behind the preview only; the widget
                // itself draws no background in transparent mode.
                LinearGradient(colors: [Color(hex: "#E9EEF4"), Color(hex: "#D8E4EE"), Color(hex: "#F3E8EE")],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                LauncherGridView(config: config, mode: previewMode,
                                 showEmptyPlaceholders: true) { index in
                    replaceIndex = index
                }
                .padding(10)
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1))

            Text("预览底色是模拟壁纸；真透明模式下小组件本身没有背景，换壁纸、挪位置都照样透明。点任意格子换 App。")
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
            Text("已填 \(config.filledCount)/16 格")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("样式").font(.headline)
            TextField("组件名称", text: $config.name)
                .textFieldStyle(.roundedBorder)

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
            if config.showNames {
                colorRow(title: "名字颜色", hex: $config.nameColorHex)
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
                ForEach(0..<16, id: \.self) { index in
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
                    config.slots.move(fromOffsets: source, toOffset: destination)
                }
            }
            .frame(height: 420)
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
        }
    }

    private func slotEditor(index: Int) -> some View {
        NavigationStack {
            Form {
                if let slot = config.slots[index] {
                    Section("当前应用") {
                        LabeledContent("名称", value: slot.name)
                        LabeledContent("Bundle ID", value: slot.bundleID)
                    }
                    Section("改名") {
                        TextField("显示名称", text: Binding(
                            get: { config.slots[index]?.name ?? "" },
                            set: { config.slots[index]?.name = $0 }))
                    }
                    Section("换图标") {
                        PhotosPicker(selection: $slotPhoto, matching: .images) {
                            Label("换图标（相册）", systemImage: "photo")
                        }
                        Button {
                            showSlotFileImporter = true
                        } label: {
                            Label("换图标（文件）", systemImage: "folder")
                        }
                        Button("恢复原图标") {
                            catalog.removeCustomIcon(for: slot.bundleID)
                            if let entry = catalog.entries.first(where: { $0.bundleID == slot.bundleID }) {
                                config.slots[index]?.iconData =
                                    ImageHelpers.resizedPNGData(catalog.icon(for: entry))
                            }
                            config.slots[index]?.customIcon = false
                        }
                        Text("透明 PNG 原样保留，不加底、不裁圆；换好的图标会记住，下次勾选这个 App 自动用。透明图标建议把图标形状选「无形状」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Section {
                        Button("测试打开这个 App") {
                            let result = PrivateLaunch.open(bundleID: slot.bundleID,
                                                            name: slot.name,
                                                            urlScheme: slot.urlScheme)
                            state.showToast(result.method)
                        }
                    }
                } else {
                    Text("这个格子是空的")
                }
            }
            .navigationTitle("编辑格子 \(index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { editSlotIndex = nil }
                }
            }
            .onChange(of: slotPhoto) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        applySlotIcon(image, index: index)
                    }
                }
            }
            .fileImporter(isPresented: $showSlotFileImporter,
                          allowedContentTypes: [.png, .image]) { result in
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
