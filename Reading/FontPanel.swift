import SwiftUI
import UniformTypeIdentifiers

enum ReaderFont {
    static var choice: String {
        get { UserDefaults.standard.string(forKey: "reader.fontChoice") ?? "default" }
        set { UserDefaults.standard.set(newValue, forKey: "reader.fontChoice") }
    }
    static var customFile: String? {
        get { UserDefaults.standard.string(forKey: "reader.fontFile") }
        set { UserDefaults.standard.set(newValue, forKey: "reader.fontFile") }
    }
    static var fontsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fonts")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// 传给阅读引擎的覆盖字体名，空=不覆盖（按精排）
    static var overrideFamily: String {
        switch choice {
        case "song": return "Songti SC"
        case "kai": return "Kaiti SC"
        default: return choice.hasPrefix("custom:") ? "BookCustom" : ""
        }
    }
}

struct FontPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var choice = ReaderFont.choice
    @State private var showImporter = false
    @State private var busy = false
    @State private var message: String?
    let onChange: () -> Void

    private var options: [(String, String)] {
        var list = [("default", "默认"), ("song", "宋体（手机字体）"), ("kai", "楷体（手机字体）")]
        let files = (try? FileManager.default.contentsOfDirectory(atPath: ReaderFont.fontsDirectory.path)) ?? []
        for file in files.sorted() where file != "jinkai.ttf" {
            list.append(("custom:" + file, (file as NSString).deletingPathExtension))
        }
        return list
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(options, id: \.0) { option in
                    Button {
                        select(option.0)
                    } label: {
                        HStack {
                            Text(option.1).foregroundStyle(.primary)
                            Spacer()
                            if choice == option.0 {
                                Image(systemName: "checkmark").foregroundStyle(.blue)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        if option.0.hasPrefix("custom:") {
                            Button("删除", role: .destructive) { deleteFont(option.0) }
                        }
                    }
                }
                Section {
                    Button("导入字体") { showImporter = true }
                    if busy { Text("下载仓耳今楷中…").font(.caption).foregroundStyle(.secondary) }
                    if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("字体")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showImporter) {
                DocumentPicker(contentTypes: [.font]) { urls in
                    showImporter = false
                    guard let url = urls.first else { return }
                    let name = url.lastPathComponent
                    let dest = ReaderFont.fontsDirectory.appendingPathComponent(name)
                    try? FileManager.default.removeItem(at: dest)
                    do {
                        try FileManager.default.copyItem(at: url, to: dest)
                        ReaderFont.customFile = name
                        select("custom:" + name)
                    } catch {
                        message = "导入失败：\(error.localizedDescription)"
                    }
                } onCancel: { showImporter = false }
                .ignoresSafeArea()
            }
        }
    }

    private func deleteFont(_ value: String) {
        let file = String(value.dropFirst("custom:".count))
        try? FileManager.default.removeItem(at: ReaderFont.fontsDirectory.appendingPathComponent(file))
        if choice == value { select("default") }
    }

    private func select(_ value: String) {
        if value.hasPrefix("custom:") {
            ReaderFont.customFile = String(value.dropFirst("custom:".count))
        }
        choice = value
        ReaderFont.choice = value
        onChange()
    }

    private func downloadJinKai() async {
        busy = true
        defer { busy = false }
        let encoded = "仓耳今楷05-W04.ttf".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? ""
        guard let url = URL(string: "http://www.tsanger.cn/download/\(encoded)") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard data.count > 1_000_000 else { message = "下载失败，稍后再试"; return }
            try data.write(to: ReaderFont.fontsDirectory.appendingPathComponent("jinkai.ttf"))
            ReaderFont.customFile = "jinkai.ttf"
            choice = "jinkai"
            ReaderFont.choice = "jinkai"
            onChange()
        } catch {
            message = "下载失败：\(error.localizedDescription)"
        }
    }
}
