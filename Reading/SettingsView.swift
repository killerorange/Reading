import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage(AppAppearance.key) private var appearance = "system"
    @State private var backupItem: BackupItem?
    @State private var showRestorePicker = false
    @State private var showImporter = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PageHeader(title: "设置")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    ProfileCard()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
                Section("书籍") {
                    Button {
                        showImporter = true
                    } label: {
                        Label("导入书籍", systemImage: "plus.circle")
                    }
                }
                Section("存储") {
                    NavigationLink {
                        StorageView()
                    } label: {
                        Label("存储管理", systemImage: "internaldrive")
                    }
                }
                Section("阅读") {
                    Picker("外观", selection: $appearance) {
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                        Text("跟随系统").tag("system")
                    }
                    LabeledContent("整体缩放", value: "阅读页主题面板")
                }
                Section("备份与恢复") {
                    Button {
                        do {
                            backupItem = BackupItem(url: try BackupService.exportFile(store: store))
                        } catch {
                            message = "备份失败：\(error.localizedDescription)"
                        }
                    } label: {
                        Label("导出备份", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        showRestorePicker = true
                    } label: {
                        Label("从备份恢复", systemImage: "square.and.arrow.down")
                    }
                    Text("备份包含笔记、阅读统计、进度、状态与排版设置，不含书籍文件。恢复时按书名和作者匹配已导入的书。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showImporter) {
                DocumentPicker { urls in
                    for url in urls { store.importEPUB(from: url) }
                    showImporter = false
                } onCancel: {
                    showImporter = false
                }
                .ignoresSafeArea()
            }
            .sheet(item: $backupItem) { item in
                ShareSheet(items: [item.url])
            }
            .sheet(isPresented: $showRestorePicker) {
                DocumentPicker(contentTypes: [.json]) { urls in
                    showRestorePicker = false
                    guard let url = urls.first else { return }
                    do {
                        message = try BackupService.restore(from: url, store: store)
                    } catch {
                        message = "恢复失败：\(error.localizedDescription)"
                    }
                } onCancel: {
                    showRestorePicker = false
                }
                .ignoresSafeArea()
            }
            .alert("备份与恢复", isPresented: Binding(get: { message != nil },
                                                    set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(message ?? "") }
        }
    }
}

private struct BackupItem: Identifiable {
    let id = UUID()
    let url: URL
}
