# 阅读

单人自用的 iOS 精排阅读器：只读多看精排 EPUB 和少量 TXT，按作者设置原样还原排版。

- SwiftUI（iOS 26 液态玻璃）+ WKWebView 渲染
- 首页四栏：书架 / 笔记 / 阅读时间 / 设置
- 笔记只有高亮划线和添加想法，可导出 Markdown
- 无账号、无书源、无 RSS、无听书

构建：GitHub Actions 手动触发 `Build unsigned IPA`，产物为未签名 IPA，SideStore 自签安装。
