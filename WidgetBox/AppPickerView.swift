import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct AppPickerView: View {
    @EnvironmentObject var catalog: AppCatalog
    @Environment(\.dismiss) var dismiss

    /// Multi-select fills slots in check order; single-select replaces one slot.
    var multiSelect: Bool
    var maxCount: Int = 16
    var onDoneMulti: (([CatalogEntry]) -> Void)? = nil
    var onPickSingle: ((CatalogEntry) -> Void)? = nil

    @State private var search = ""
    @State private var filter: CatalogFilter = .recommended
    @State private var selected: [String] = []
    @State private var showCustomAdd = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if catalog.isLookingUp {
                    HStack {
                        ProgressView()
                        Text("正在补全名称和图标 \(catalog.lookupDone)/\(catalog.lookupTotal)")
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
                        row(entry)
                    }
                }
                .listStyle(.plain)
            }
            .searchable(text: $search, prompt: "搜名称或 Bundle ID")
            .navigationTitle(multiSelect ? "勾选添加（\(selected.count)/\(maxCount)）" : "选择应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if multiSelect {
                        Button("完成") {
                            let entries = selected.compactMap { id in
                                catalog.entries.first(where: { $0.bundleID == id })
                            }
                            onDoneMulti?(entries)
                            dismiss()
                        }
                        .disabled(selected.isEmpty)
                        .fontWeight(.semibold)
                    }
                }
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        Picker("筛选", selection: $filter) {
                            ForEach(CatalogFilter.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.menu)
                        Spacer()
                        Button {
                            showCustomAdd = true
                        } label: {
                            Label("自定义添加", systemImage: "plus.circle")
                        }
                    }
                }
            }
            .sheet(isPresented: $showCustomAdd) {
                CustomAppAddView()
                    .environmentObject(catalog)
            }
            .task {
                if catalog.entries.isEmpty { await catalog.refresh() }
            }
        }
    }

    private func row(_ entry: CatalogEntry) -> some View {
        Button {
            if multiSelect {
                if let index = selected.firstIndex(of: entry.bundleID) {
                    selected.remove(at: index)
                } else if selected.count < maxCount {
                    selected.append(entry.bundleID)
                }
            } else {
                onPickSingle?(entry)
                dismiss()
            }
        } label: {
            HStack(spacing: 12) {
                Image(uiImage: catalog.icon(for: entry))
                    .resizable()
                    .scaledToFit()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(entry.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if catalog.isSignedGuess(entry) {
                    Text("签名")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.2), in: Capsule())
                }
                if multiSelect {
                    if let index = selected.firstIndex(of: entry.bundleID) {
                        ZStack {
                            Circle().fill(Color.accentColor).frame(width: 26, height: 26)
                            Text("\(index + 1)")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        }
                    } else {
                        Circle()
                            .strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1.5)
                            .frame(width: 26, height: 26)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id("\(entry.bundleID)-\(catalog.iconVersion)")
    }
}

struct CustomAppAddView: View {
    @EnvironmentObject var catalog: AppCatalog
    @Environment(\.dismiss) var dismiss

    @State private var bundleID = ""
    @State private var name = ""
    @State private var urlScheme = ""
    @State private var iconImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var showIconFileImporter = false
    @State private var showAdvanced = false

    var body: some View {
        NavigationStack {
            Form {
                Section("应用信息") {
                    TextField("Bundle ID，如 com.example.app", text: $bundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("名称", text: $name)
                }
                Section("图标") {
                    HStack {
                        if let iconImage {
                            Image(uiImage: iconImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color.secondary.opacity(0.2))
                                .frame(width: 56, height: 56)
                                .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            PhotosPicker(selection: $photoItem, matching: .images) {
                                Label("换图标（相册）", systemImage: "photo")
                            }
                            Button {
                                showIconFileImporter = true
                            } label: {
                                Label("换图标（文件）", systemImage: "folder")
                            }
                        }
                    }
                    Text("透明底 PNG 会原样保留，适合透明图标桌面。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    DisclosureGroup("高级（平时不用填）", isExpanded: $showAdvanced) {
                        TextField("URL Scheme，如 weixin://", text: $urlScheme)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("点开优先按 Bundle ID 直接打开；只有打不开时才用这个兜底。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("自定义添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        catalog.addCustomApp(
                            bundleID: bundleID.trimmingCharacters(in: .whitespaces),
                            name: name.trimmingCharacters(in: .whitespaces),
                            icon: iconImage,
                            urlScheme: urlScheme.trimmingCharacters(in: .whitespaces))
                        dismiss()
                    }
                    .disabled(bundleID.trimmingCharacters(in: .whitespaces).isEmpty
                              || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        iconImage = image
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
                    iconImage = image
                }
            }
        }
    }
}
