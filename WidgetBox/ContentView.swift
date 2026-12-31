import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var catalog: AppCatalog

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("组件库", systemImage: "square.grid.2x2") }
            CatalogView()
                .tabItem { Label("全部应用", systemImage: "app.badge") }
            DiagnosticsView()
                .tabItem { Label("诊断", systemImage: "stethoscope") }
        }
        .overlay(alignment: .bottom) {
            if let toast = state.toast {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 64)
                    .transition(.opacity)
            }
        }
        .task {
            if catalog.entries.isEmpty { await catalog.refresh() }
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject var state: AppState
    @State private var editing: WidgetSetConfig?
    @State private var renaming: WidgetSetConfig?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if state.saveFailed {
                        Label("共享容器不可达，保存的组件小组件可能读不到，请看诊断页",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(state.sets) { config in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(config.name).font(.headline)
                                Spacer()
                                Text("\(config.style.rawValue) · \(config.filledInStyle)/\(config.slotCount)")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Menu {
                                    Button("改名") {
                                        renaming = config
                                        renameText = config.name
                                    }
                                    Button("复制一份") { state.duplicate(config) }
                                    Button("删除", role: .destructive) { state.delete(config) }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                            }
                            ZStack {
                                LinearGradient(colors: [Color(hex: "#E9EEF4"), Color(hex: "#F3E8EE")],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)
                                LauncherGridView(config: config, mode: .transparent)
                                    .padding(8)
                            }
                            .aspectRatio(config.style.isWide ? 2.14 : 1, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            .onTapGesture { editing = config }
                        }
                        .padding()
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
                    }
                    addToHomeScreenHelp
                }
                .padding()
            }
            .navigationTitle("六豆组件盒")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(WidgetStyleKind.allCases) { style in
                            Button {
                                editing = state.addSet(style: style)
                            } label: {
                                Label(style.rawValue, systemImage: style.systemImage)
                            }
                        }
                    } label: {
                        Label("新建组件", systemImage: "plus")
                    }
                }
            }
            .navigationDestination(item: $editing) { config in
                EditorView(config: config)
            }
            .alert("改名", isPresented: Binding(
                get: { renaming != nil },
                set: { if !$0 { renaming = nil } })) {
                TextField("名称", text: $renameText)
                Button("取消", role: .cancel) { renaming = nil }
                Button("保存") {
                    if var config = renaming {
                        config.name = renameText
                        state.update(config)
                    }
                    renaming = nil
                }
            }
        }
    }

    private var addToHomeScreenHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("怎么放到桌面").font(.headline)
            Text("1. 长按桌面空白处 → 编辑 → 添加小组件。我们的 App 名字是空白的（为了桌面无名），在列表里认彩色格子图标，名字处是空的那个就是。\n2. 三个入口靠说明区分：真透明、玻璃模糊、彩色背景。4×4/轨道环/钟表/彩点环选大号；没长按选套装时默认显示最近编辑的那一套。\n3. 添加后小组件下方不会显示名称，只有图标和 App 名字；桌面上 App 图标下面也是空白。\n4. 长按小组件 → 编辑小组件 → 选择要显示的那一套，样式随套装决定。保存多套全部免费。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
    }
}

struct CatalogView: View {
    @EnvironmentObject var catalog: AppCatalog
    @State private var search = ""
    @State private var filter: CatalogFilter = .recommended
    @State private var showCustomAdd = false
    @State private var detail: CatalogEntry?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if catalog.isLoading || catalog.isLookingUp {
                    HStack {
                        ProgressView()
                        Text(catalog.isLoading
                             ? "正在识别全部应用…"
                             : "正在补全名称和图标 \(catalog.lookupDone)/\(catalog.lookupTotal)")
                            .font(.footnote)
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(0.12))
                }
                if let lookupError = catalog.lastLookupError {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(.orange)
                        Text(lookupError).font(.footnote)
                        Spacer()
                        Button("重新补全") { Task { await catalog.retryLookup() } }
                            .font(.footnote.bold())
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.12))
                }
                List {
                    ForEach(catalog.filtered(filter, search: search)) { entry in
                        Button { detail = entry } label: {
                            HStack(spacing: 12) {
                                Image(uiImage: catalog.icon(for: entry))
                                    .resizable().scaledToFit()
                                    .frame(width: 44, height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name).foregroundStyle(.primary).lineLimit(1)
                                    Text(entry.bundleID)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if catalog.isSignedGuess(entry) {
                                    Text("签名")
                                        .font(.caption2)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.2), in: Capsule())
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id("\(entry.bundleID)-\(catalog.iconVersion)")
                        .swipeActions {
                            if entry.category == .custom {
                                Button("删除", role: .destructive) {
                                    catalog.deleteCustomApp(entry)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .searchable(text: $search, prompt: "搜名称或 Bundle ID")
            .navigationTitle("全部应用（\(catalog.entries.count)）")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("筛选", selection: $filter) {
                            ForEach(CatalogFilter.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        Divider()
                        Button("自定义添加") { showCustomAdd = true }
                        Button("重新识别") { Task { await catalog.refresh() } }
                        Button("重新补全名称图标") { Task { await catalog.retryLookup() } }
                        Toggle("联网补全名称图标", isOn: $catalog.lookupEnabled)
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                }
            }
            .sheet(isPresented: $showCustomAdd) {
                CustomAppAddView().environmentObject(catalog)
            }
            .sheet(item: $detail) { entry in
                CatalogDetailView(entry: entry).environmentObject(catalog)
            }
        }
    }
}

struct CatalogDetailView: View {
    @EnvironmentObject var catalog: AppCatalog
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) var dismiss
    var entry: CatalogEntry
    @State private var nameText = ""
    @State private var iconPhoto: PhotosPickerItem?
    @State private var showIconFileImporter = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        Image(uiImage: catalog.icon(for: entry))
                            .resizable().scaledToFit()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .id(catalog.iconVersion)
                        VStack(alignment: .leading) {
                            Text(entry.name).font(.headline)
                            Text(entry.bundleID).font(.caption).foregroundStyle(.secondary)
                            Text("\(entry.category.rawValue) · \(entry.source)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("换图标（记住）") {
                    PhotosPicker(selection: $iconPhoto, matching: .images) {
                        Label("换图标（相册）", systemImage: "photo")
                    }
                    Button {
                        showIconFileImporter = true
                    } label: {
                        Label("换图标（文件）", systemImage: "folder")
                    }
                    if catalog.hasCustomIcon(entry.bundleID) {
                        Button("恢复原图标") {
                            catalog.removeCustomIcon(for: entry.bundleID)
                            state.showToast("已恢复原图标")
                        }
                    }
                    Text("透明 PNG 原样保留，不加底、不裁圆；换好后记住，下次勾选这个 App 自动用这个图标。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("改名（记住）") {
                    TextField("名称", text: $nameText)
                    Button("保存名称") {
                        catalog.setNameOverride(nameText, for: entry.bundleID)
                        state.showToast("名称已保存")
                        dismiss()
                    }
                    .disabled(nameText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Section {
                    Button("复制 Bundle ID") {
                        UIPasteboard.general.string = entry.bundleID
                        state.showToast("已复制 \(entry.bundleID)")
                    }
                    Button("测试打开") {
                        let result = PrivateLaunch.open(bundleID: entry.bundleID,
                                                        name: entry.name,
                                                        urlScheme: entry.urlScheme)
                        state.showToast(result.method)
                    }
                }
            }
            .navigationTitle("应用详情")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { nameText = entry.name }
            .onChange(of: iconPhoto) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        catalog.setCustomIcon(image, for: entry.bundleID)
                        state.showToast("图标已换好并记住")
                    }
                }
            }
            .fileImporter(isPresented: $showIconFileImporter,
                          allowedContentTypes: [.image, .png, .jpeg, .heic, .heif, .gif, .tiff, .bmp, .webP, .data]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url),
                   let image = UIImage(data: data) {
                    catalog.setCustomIcon(image, for: entry.bundleID)
                    state.showToast("图标已换好并记住")
                }
            }
        }
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var catalog: AppCatalog

    var body: some View {
        NavigationStack {
            List {
                Section("基本") {
                    row("系统", "iOS \(UIDevice.current.systemVersion) / \(UIDevice.current.model)")
                    row("主包名", Bundle.main.bundleIdentifier ?? "未知")
                    row("版本", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")
                    row("保存的组件", "\(state.sets.count) 套")
                }
                Section("共享容器（App 与小组件传数据）") {
                    Text(SharedStore.groupStatus().detail)
                        .font(.footnote)
                        .textSelection(.enabled)
                }
                Section("全部应用识别") {
                    row("识别总数", "\(catalog.entries.count)")
                    row("第三方", "\(catalog.count(of: .user))")
                    row("系统", "\(catalog.count(of: .system))")
                    row("我的应用", "\(catalog.count(of: .custom))")
                    row("签名安装（推测）", "\(catalog.entries.filter { catalog.isSignedGuess($0) }.count)")
                    row("联网补全", catalog.lookupEnabled ? "开" : "关")
                    if let lookupError = catalog.lastLookupError {
                        Text(lookupError).font(.footnote).foregroundStyle(.orange)
                    }
                }
                Section("私有接口") {
                    row("LSApplicationWorkspace 类", PrivateLaunch.workspaceClassExists() ? "存在" : "不存在")
                    row("按 Bundle ID 打开方法", PrivateLaunch.openSelectorExists() ? "存在" : "不存在")
                    row("CHSMutableWidgetDescriptor 类（本进程）",
                        NSClassFromString("CHSMutableWidgetDescriptor") != nil ? "存在" : "本进程看不到（正常，它在小组件进程里）")
                    let diag = SharedStore.loadDiag()
                    row("小组件进程 descriptor 类",
                        diag.descriptorClassFound.map { $0 ? "存在" : "不存在" } ?? "小组件还没运行过")
                    row("真透明钩子（拦截 descriptor 返回）",
                        diag.descriptorHookInstalled.map { $0 ? "已安装" : "未安装" } ?? "小组件还没运行过")
                    row("XPC 导出对象类",
                        diag.exportedObjectClassFound.map { $0 ? "存在" : "不存在" } ?? "小组件还没运行过")
                    row("descriptor 已改写次数",
                        diag.descriptorTransformCount.map { "\($0) 次" } ?? "小组件还没运行过")
                    if let descriptorError = diag.descriptorLastError {
                        row("descriptor 改写错误", descriptorError)
                    }
                    row("最近小组件 kind", diag.lastKindSeen ?? "无")
                    row("桌面正在显示的套装",
                        diag.lastSetName.map { "\($0) · \(diag.lastSetStyle ?? "")" } ?? "小组件还没运行过")
                    row("时钟/转动效果（私有接口）",
                        diag.clockEffectAvailable.map {
                            $0 ? "已构造成功，指针与轨道环连续转动"
                               : "构造失败，已用每分钟刷新兜底"
                        } ?? "还没记录（桌面小组件刷新后显示）")
                    row("本进程时钟效果构造",
                        ClockHand.effectAvailable() ? "成功" : "失败")
                    if let tap = diag.lastOrbitTapAt {
                        row("轨道环中心最近点击",
                            tap.formatted(date: .numeric, time: .standard))
                    }
                }
                Section("小组件入口") {
                    row("真透明", WidgetKindID.transparent)
                    row("玻璃模糊", WidgetKindID.glass)
                    row("彩色背景", WidgetKindID.color)
                    Text("下方名称隐藏方法：主 App、扩展与 configurationDisplayName 都设为空白字符（U+2800），descriptor 显示名也改为空白。桌面图标与小组件下方都不显示名字，添加列表里认彩色格子图标、靠说明文字区分三个入口。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("最近打开") {
                    let diag = SharedStore.loadDiag()
                    row("应用", diag.lastOpenName ?? "无")
                    row("Bundle ID", diag.lastOpenBundleID ?? "无")
                    row("方式", diag.lastOpenMethod ?? "无")
                    row("结果", diag.lastOpenSuccess.map { $0 ? "成功" : "失败" } ?? "无")
                    if let date = diag.lastOpenAt {
                        row("时间", date.formatted(date: .numeric, time: .standard))
                    }
                }
                Section("识别日志") {
                    ForEach(Array(catalog.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption).textSelection(.enabled)
                    }
                }
                Section {
                    Button("重新识别全部应用") {
                        Task { await catalog.refresh() }
                    }
                    Button("重新补全名称和图标") {
                        Task { await catalog.retryLookup() }
                    }
                    Button("复制诊断报告") {
                        UIPasteboard.general.string = report()
                        state.showToast("诊断报告已复制")
                    }
                }
            }
            .navigationTitle("诊断")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.footnote)
    }

    private func report() -> String {
        let diag = SharedStore.loadDiag()
        return """
        六豆组件盒诊断
        iOS \(UIDevice.current.systemVersion) / \(UIDevice.current.model)
        主包名 \(Bundle.main.bundleIdentifier ?? "?")
        \(SharedStore.groupStatus().detail)
        识别总数 \(catalog.entries.count)（第三方 \(catalog.count(of: .user))、系统 \(catalog.count(of: .system))、我的应用 \(catalog.count(of: .custom))）
        LSApplicationWorkspace: \(PrivateLaunch.workspaceClassExists())，打开方法: \(PrivateLaunch.openSelectorExists())
        descriptor 类(小组件进程): \(String(describing: diag.descriptorClassFound))，钩子: \(String(describing: diag.descriptorHookInstalled))，XPC类: \(String(describing: diag.exportedObjectClassFound))，改写次数: \(String(describing: diag.descriptorTransformCount))，改写错误: \(diag.descriptorLastError ?? "无")，kind: \(diag.lastKindSeen ?? "无")
        补全错误: \(catalog.lastLookupError ?? "无")
        时钟转动效果: 小组件进程=\(String(describing: diag.clockEffectAvailable)) 本进程=\(ClockHand.effectAvailable())
        最近打开: \(diag.lastOpenName ?? "无") \(diag.lastOpenBundleID ?? "") \(diag.lastOpenMethod ?? "") 成功=\(String(describing: diag.lastOpenSuccess))
        日志:
        \(catalog.log.joined(separator: "\n"))
        """
    }
}
