import UIKit

/// 新建或编辑想法
struct NoteDraft: Identifiable {
    let id = UUID()
    let quote: String
    let initial: String
    let save: (String) -> Void
}

struct PageNote {
    let rect: CGRect
    let text: String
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
            case "mark":
                if let id = (info?["id"] as? String).flatMap(UUID.init(uuidString:)),
                   let rect = Self.rect(info?["rect"]) {
                    self.showMarkMenu(id, at: rect)
                }
            case "link":
                if let href = info?["href"] as? String { self.follow(href) }
            default:
                self.zoneTap(point)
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
            guard selecting else { return }
            selectionPoint = point
            trackEdge(point)
            select("return window.__marks.extend(x, y);", point)
        case .ended, .cancelled, .failed:
            guard selecting else { return }
            selecting = false
            stopEdgeTurning()
            select("return window.__marks.extend(x, y);", point, finish: true)
        default:
            break
        }
    }

    func dragHandle(isStart: Bool, finger point: CGPoint, phase: UIGestureRecognizer.State) {
        session.activity()
        // 手指在手柄圆点上，取字位置上下偏移到文字行中部
        let target = CGPoint(x: point.x, y: point.y + (isStart ? 16 : -16))
        selectionPoint = target
        switch phase {
        case .began:
            overlay.hideMenu()
            script("return window.__marks.grab(s);", ["s": isStart]) { _ in }
        case .changed:
            trackEdge(point)
            select("return window.__marks.extend(x, y);", target)
        case .ended, .cancelled, .failed:
            stopEdgeTurning()
            select("return window.__marks.extend(x, y);", target, finish: true)
        default:
            break
        }
    }

    // MARK: - 边缘翻页

    /// 停在左右边缘或正文上下方超过 0.6 秒翻一页，不松手则每 0.9 秒再翻
    private func trackEdge(_ point: CGPoint) {
        finger = point
        let size = container.bounds.size
        let safe = container.window?.safeAreaInsets ?? .zero
        var direction = 0
        if point.x > size.width - 16 || point.y > size.height - 22 { direction = 1 }
        else if point.x < 16 || point.y < max(20, safe.top - 12) { direction = -1 }
        guard direction != edgeDirection else { return }
        stopEdgeTurning()
        guard direction != 0 else { return }
        edgeDirection = direction
        edgeTask = Task { [weak self] in
            var delay = 600
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                self?.turnWhileSelecting(direction)
                delay = 900
            }
        }
    }

    func stopEdgeTurning() {
        edgeTask?.cancel()
        edgeTask = nil
        edgeDirection = 0
    }

    private func turnWhileSelecting(_ direction: Int) {
        session.activity()
        script("return window.__marks.turn(d, x, y);",
               ["d": direction, "x": Double(selectionPoint.x), "y": Double(selectionPoint.y)]) { [weak self] info in
            guard let self, let info, let page = info["page"] else { return }
            self.applySelectionTurn(page)
            self.showSelection(from: info["selection"] as? [String: Any])
        }
    }

    @discardableResult
    private func showSelection(from info: [String: Any]?) -> [CGRect] {
        let rects = (info?["rects"] as? [Any])?.compactMap { Self.rect($0) } ?? []
        selectedText = info?["text"] as? String ?? ""
        overlay.showSelection(rects, hasStart: info?["hasStart"] as? Bool ?? false,
                              hasEnd: info?["hasEnd"] as? Bool ?? false)
        return rects
    }

    /// 拖动时同一时间只跑一个脚本，只保留最新位置
    private func select(_ body: String, _ point: CGPoint, finish: Bool = false) {
        let arguments: [String: Any] = ["x": Double(point.x), "y": Double(point.y)]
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
            let rects = self.showSelection(from: info)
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
        overlay.showMenu([
            ReaderOverlayView.textButton("复制") { [weak self] in
                guard let self else { return }
                UIPasteboard.general.string = Annotation.clean(self.selectedText)
                self.clearSelection()
            },
            ReaderOverlayView.textButton("高亮") { [weak self] in self?.showStyles(near: rect) },
            ReaderOverlayView.textButton("笔记") { [weak self] in self?.newNote() },
            ReaderOverlayView.textButton("编辑") { [weak self] in self?.editSelection() },
        ], near: rect)
    }

    private func showStyles(near rect: CGRect) {
        overlay.showMenu(MarkStyle.allCases.map { style in
            ReaderOverlayView.styleButton(style, selected: false) { [weak self] in
                self?.withSelection { item, replaced in
                    var item = item
                    item.style = style
                    item.thought = Self.thoughts(replaced)
                    self?.insert(item, replacing: replaced)
                }
                self?.clearSelection()
            }
        }, near: rect)
    }

    private func newNote() {
        overlay.hideMenu()
        withSelection { [weak self] item, replaced in
            guard let self else { return }
            self.clearSelection()
            self.draft = NoteDraft(quote: item.displayQuote, initial: Self.thoughts(replaced)) { [weak self] text in
                var item = item
                item.thought = text
                if let style = replaced.last?.style { item.style = style }
                self?.insert(item, replacing: replaced)
            }
        }
    }

    /// 选字编辑：改字或删除（清空保存即删除），写回本章文件并重排
    private func editSelection() {
        overlay.hideMenu()
        guard let spine = currentSpine else { return }
        script("return window.__marks.anchor();") { [weak self] info in
            guard let self, let info, let anchor = TextAnchor(js: info) else { return }
            self.clearSelection()
            let path = self.book.spine[spine].path
            self.editDraft = NoteDraft(quote: "编辑原文（清空保存即删除）", initial: anchor.quote) { [weak self] text in
                guard let self else { return }
                let ok = BookEditor.editOnce(extracted: self.book.rootURL, chapterPath: path,
                                             quote: anchor.quote, prefix: anchor.prefix,
                                             suffix: anchor.suffix, textStart: anchor.textStart,
                                             replacement: text)
                self.editMessage = ok ? "已保存修改" : "没找到原文位置，未修改"
                if ok { self.reloadChapter() }
            }
        }
    }

    private func showMarkMenu(_ id: UUID, at rect: CGRect) {
        let store = AnnotationStore.shared
        guard let item = store.items(for: progressKey).first(where: { $0.id == id }) else { return }
        var buttons = MarkStyle.allCases.map { style in
            ReaderOverlayView.styleButton(style, selected: style == item.style) { [weak self] in
                guard let self else { return }
                store.update(id, bookKey: self.progressKey, style: style)
                self.overlay.dismiss()
            }
        }
        buttons.append(ReaderOverlayView.iconButton("square.and.pencil", label: "想法") { [weak self] in
            guard let self else { return }
            self.overlay.dismiss()
            let key = self.progressKey
            self.draft = NoteDraft(quote: item.displayQuote, initial: item.thought) { text in
                store.update(id, bookKey: key, thought: text)
            }
        })
        buttons.append(ReaderOverlayView.iconButton("trash", label: "删除") { [weak self] in
            guard let self else { return }
            store.delete(id, bookKey: self.progressKey)
            self.overlay.dismiss()
        })
        overlay.showMenu(buttons, near: rect)
    }

    /// 回调：当前选区生成的新标注，以及与它重叠、将被合并的旧标注
    private func withSelection(_ body: @escaping (Annotation, [Annotation]) -> Void) {
        guard let spine = currentSpine else { return }
        script("return window.__marks.anchor();") { [weak self] info in
            guard let self, let info, let anchor = TextAnchor(js: info) else { return }
            let ids = Set((info["merged"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
            let replaced = AnnotationStore.shared.items(for: self.progressKey).filter { ids.contains($0.id) }
            var item = Annotation(style: .yellow, chapterPath: self.book.spine[spine].path,
                                  chapterTitle: self.chapterTitle(spine), spineIndex: spine, anchor: anchor)
            if let earliest = replaced.map(\.createdAt).min() { item.createdAt = earliest }
            body(item, replaced)
        }
    }

    private static func thoughts(_ items: [Annotation]) -> String {
        items.map(\.thought).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private func insert(_ item: Annotation, replacing: [Annotation]) {
        AnnotationStore.shared.add(item, replacing: Set(replacing.map(\.id)),
                                   bookKey: progressKey, title: book.title, author: book.author)
    }

    func clearSelection() {
        stopEdgeTurning()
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
