import UIKit

/// 新建或编辑想法
struct NoteDraft: Identifiable {
    let id = UUID()
    let quote: String
    let initial: String
    let save: (String) -> Void
}

/// 脚注、选字、高亮
extension ReaderEngine {
    /// 供页面绘制的本章高亮
    func marksJS(for chapterPath: String, books: [String: BookAnnotations]? = nil) -> [[String: Any]] {
        let items = (books ?? AnnotationStore.shared.books)[progressKey]?.items ?? []
        return items.filter { $0.chapterPath == chapterPath }.map { item in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            item.style.uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
            return ["id": item.id.uuidString, "anchor": item.anchor.js,
                    "underline": item.style == .underline,
                    "rgb": "\(Int(r * 255)),\(Int(g * 255)),\(Int(b * 255))"]
        }
    }

    // MARK: - 点按

    func contentTap(at point: CGPoint) {
        script("return window.__marks.tap(x, y);", ["x": Double(point.x), "y": Double(point.y)]) { [weak self] info in
            guard let self else { return }
            switch info?["kind"] as? String {
            case "note":
                if let text = info?["text"] as? String, let rect = Self.rect(info?["rect"]) {
                    self.overlay.showNote(text, from: rect)
                }
            case "mark":
                if let id = (info?["id"] as? String).flatMap(UUID.init(uuidString:)),
                   let rect = Self.rect(info?["rect"]) {
                    self.showMarkMenu(id, at: rect)
                }
            case "link":
                if let href = info?["href"] as? String { self.follow(href) }
            default:
                self.zoneTap(point.x)
            }
        }
    }

    // MARK: - 长按选字

    @objc func longPressed(_ gesture: UILongPressGestureRecognizer) {
        let point = gesture.location(in: container)
        switch gesture.state {
        case .began:
            guard canSelect else { return }
            session.activity()
            overlay.dismiss()
            selecting = true
            select("return window.__marks.start(x, y);", point)
        case .changed:
            if selecting { select("return window.__marks.extend(x, y);", point) }
        case .ended, .cancelled, .failed:
            if selecting {
                selecting = false
                select("return window.__marks.extend(x, y);", point, finish: true)
            }
        default:
            break
        }
    }

    func dragHandle(isStart: Bool, to point: CGPoint, ended: Bool) {
        session.activity()
        overlay.hideMenu()
        select("return window.__marks.handle(s, x, y);", point, extra: ["s": isStart], finish: ended)
    }

    /// 拖动时同一时间只跑一个脚本，只保留最新位置
    private func select(_ body: String, _ point: CGPoint, extra: [String: Any] = [:], finish: Bool = false) {
        var arguments = extra
        arguments["x"] = Double(point.x)
        arguments["y"] = Double(point.y)
        if selectionBusy {
            pendingSelection = (body, arguments, finish || (pendingSelection?.finish ?? false))
            return
        }
        runSelection(body, arguments, finish)
    }

    private func runSelection(_ body: String, _ arguments: [String: Any], _ finish: Bool) {
        selectionBusy = true
        script(body, arguments) { [weak self] info in
            guard let self else { return }
            self.selectionBusy = false
            let rects = (info?["rects"] as? [Any])?.compactMap { Self.rect($0) } ?? []
            self.selectedText = info?["text"] as? String ?? ""
            self.overlay.showSelection(rects)
            if let next = self.pendingSelection {
                self.pendingSelection = nil
                self.runSelection(next.body, next.arguments, next.finish)
            } else if finish, let first = rects.first {
                self.showSelectionMenu(near: rects.dropFirst().reduce(first) { $0.union($1) })
            }
        }
    }

    // MARK: - 菜单

    private func showSelectionMenu(near rect: CGRect) {
        overlay.showMenu([[
            ReaderOverlayView.textButton("复制") { [weak self] in
                guard let self else { return }
                UIPasteboard.general.string = Annotation.clean(self.selectedText)
                self.clearSelection()
            },
            ReaderOverlayView.textButton("高亮") { [weak self] in self?.showStyles(near: rect) },
            ReaderOverlayView.textButton("笔记") { [weak self] in self?.newNote() },
        ]], near: rect)
    }

    private func showStyles(near rect: CGRect) {
        overlay.showMenu([MarkStyle.allCases.map { style in
            ReaderOverlayView.styleButton(style, selected: false) { [weak self] in
                self?.withSelection { item in
                    var item = item
                    item.style = style
                    self?.insert(item)
                }
                self?.clearSelection()
            }
        }], near: rect)
    }

    private func newNote() {
        overlay.hideMenu()
        withSelection { [weak self] item in
            guard let self else { return }
            self.clearSelection()
            self.draft = NoteDraft(quote: item.displayQuote, initial: "") { [weak self] text in
                var item = item
                item.thought = text
                self?.insert(item)
            }
        }
    }

    private func showMarkMenu(_ id: UUID, at rect: CGRect) {
        let store = AnnotationStore.shared
        guard let item = store.items(for: progressKey).first(where: { $0.id == id }) else { return }
        let styles = MarkStyle.allCases.map { style in
            ReaderOverlayView.styleButton(style, selected: style == item.style) { [weak self] in
                guard let self else { return }
                store.update(id, bookKey: self.progressKey, style: style)
                self.overlay.dismiss()
            }
        }
        let actions = [
            ReaderOverlayView.textButton(item.thought.isEmpty ? "写想法" : "改想法") { [weak self] in
                guard let self else { return }
                self.overlay.dismiss()
                let key = self.progressKey
                self.draft = NoteDraft(quote: item.displayQuote, initial: item.thought) { text in
                    store.update(id, bookKey: key, thought: text)
                }
            },
            ReaderOverlayView.textButton("删除") { [weak self] in
                guard let self else { return }
                store.delete(id, bookKey: self.progressKey)
                self.overlay.dismiss()
            },
        ]
        overlay.showMenu([styles, actions], near: rect)
    }

    private func withSelection(_ body: @escaping (Annotation) -> Void) {
        guard let spine = currentSpine else { return }
        script("return window.__marks.anchor();") { [weak self] info in
            guard let self, let info, let anchor = TextAnchor(js: info) else { return }
            body(Annotation(style: .yellow, chapterPath: self.book.spine[spine].path,
                            chapterTitle: self.chapterTitle(spine), spineIndex: spine, anchor: anchor))
        }
    }

    private func insert(_ item: Annotation) {
        AnnotationStore.shared.add(item, bookKey: progressKey, title: book.title, author: book.author)
    }

    func clearSelection() {
        selecting = false
        pendingSelection = nil
        overlay.dismiss()
        script("window.__marks.clear(); return null;") { _ in }
    }

    static func rect(_ value: Any?) -> CGRect? {
        guard let d = value as? [String: Any],
              let x = d["x"] as? NSNumber, let y = d["y"] as? NSNumber,
              let w = d["w"] as? NSNumber, let h = d["h"] as? NSNumber else { return nil }
        return CGRect(x: x.doubleValue, y: y.doubleValue, width: w.doubleValue, height: h.doubleValue)
    }
}
