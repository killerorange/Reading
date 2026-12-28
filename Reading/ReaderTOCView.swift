import SwiftUI

struct TOCView: View {
    let title: String
    let entries: [EPUBTOCEntry]
    let currentID: Int?
    let select: (EPUBTOCEntry) -> Void

    var body: some View {
        NavigationStack {
            TOCTable(entries: entries, currentID: currentID, select: select)
                .ignoresSafeArea(edges: .bottom)
                .overlay { if entries.isEmpty { Text("本书没有目录") } }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// UITableView：只创建可见行，按行号直接定位，上千章也能立即打开。
private struct TOCTable: UIViewRepresentable {
    let entries: [EPUBTOCEntry]
    let currentID: Int?
    let select: (EPUBTOCEntry) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITableView {
        let table = InitialScrollTableView(frame: .zero, style: .plain)
        table.rowHeight = 52                // 定高，免去逐行估算
        table.estimatedRowHeight = 0
        table.backgroundColor = .clear
        table.initialRow = currentID        // id 即数组下标
        table.register(UITableViewCell.self, forCellReuseIdentifier: "toc")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        return table
    }

    func updateUIView(_ table: UITableView, context: Context) {}

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        let parent: TOCTable
        init(_ parent: TOCTable) { self.parent = parent }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            parent.entries.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "toc", for: indexPath)
            let entry = parent.entries[indexPath.row]
            var content = cell.defaultContentConfiguration()
            content.text = entry.title
            content.textProperties.numberOfLines = 2
            content.textProperties.color = entry.id == parent.currentID ? .tintColor : .label
            content.directionalLayoutMargins.leading = 16 + CGFloat(entry.depth) * 16
            cell.contentConfiguration = content
            cell.backgroundColor = .clear
            return cell
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: false)
            parent.select(parent.entries[indexPath.row])
        }
    }
}

/// 首次有尺寸时滚到当前章。
private final class InitialScrollTableView: UITableView {
    var initialRow: Int?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let row = initialRow, bounds.height > 0, row < numberOfRows(inSection: 0) else { return }
        initialRow = nil
        scrollToRow(at: IndexPath(row: row, section: 0), at: .middle, animated: false)
    }
}
