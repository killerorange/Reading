import SwiftUI

/// 自定义顶栏：iOS 26 工具栏会把标题文字压成省略号，标题改自己排一行。
struct PageHeader: View {
    let title: String
    var onAdd: (() -> Void)? = nil
    var menu: AnyView? = nil

    var body: some View {
        HStack {
            Text(title)
                .font(.title2.weight(.bold))
            Spacer()
            if let menu { menu }
            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.headline)
                        .frame(width: 36, height: 36)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("导入书籍")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
