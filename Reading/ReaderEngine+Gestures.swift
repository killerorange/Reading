import UIKit

extension ReaderEngine {
    // MARK: - 手势

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
        session.activity()
        if overlay.hasContent { clearSelection(); return }
        if showBars { showBars = false; return }
        guard current != nil else { return }
        let point = gesture.location(in: container)
        if waiting != nil || turning {
            // 忙的时候不查内容，直接按区域处理
            switch zone(point) {
            case -1: previousPage()
            case 1: nextPage()
            default: showBars = true
            }
        } else if let note = footnote(at: point) {
            overlay.showNote(note.text, from: note.rect, fontSize: max(12, (current?.bodyFont ?? 13) * 0.85))
        } else if busy {
            if zone(point) == 0 { showBars = true }
        } else {
            act(at: point, direction: zone(point), hitTest: true)
        }
    }

    /// 热区至少 44×44，取最近的一个
    private func footnote(at point: CGPoint) -> PageNote? {
        func distance(_ n: PageNote) -> CGFloat { hypot(point.x - n.rect.midX, point.y - n.rect.midY) }
        return current?.notes
            .filter { abs(point.x - $0.rect.midX) <= max(22, $0.rect.width / 2)
                && abs(point.y - $0.rect.midY) <= max(22, $0.rect.height / 2) }
            .min { distance($0) < distance($1) }
    }

    /// -1 上一页区域，+1 下一页区域，0 中间
    private func zone(_ point: CGPoint) -> Int {
        let ratio = point.x / max(1, container.bounds.width)
        return ratio < 0.3 ? -1 : ratio > 0.7 ? 1 : 0
    }

    private var busy: Bool { waiting != nil || turning || current?.ready != true }

    /// 页面空闲时：链接/高亮、画廊、翻页合成一次脚本调用，省掉两次往返。
    /// 脚本按发出顺序执行，连续快点每一下都会翻页。
    private func act(at point: CGPoint, direction: Int, hitTest: Bool) {
        guard let current else { return }
        let token = current.token
        script("return window.__reader.act(x, y, dir, hit);",
               ["x": Double(point.x), "y": Double(point.y), "dir": direction, "hit": hitTest]) { [weak self] info in
            guard let self, token == current.token, current === self.current else { return }
            switch info?["kind"] as? String {
            case "mark":
                if let id = (info?["id"] as? String).flatMap(UUID.init(uuidString:)),
                   let rect = Self.rect(info?["rect"]) {
                    self.showMarkMenu(id, at: rect)
                }
            case "link":
                if let href = info?["href"] as? String { self.follow(href) }
            case "turned":
                guard let value = info?["info"] else { return }
                self.store(value, in: current, keepOffset: false)
                self.offset = current.offset
                self.publish(current)
            case "gallery":
                break
            default:    // 本章首尾页（edge）、中间区域没点中东西、或脚本出错
                if direction > 0 { self.nextPage() }
                else if direction < 0 { self.previousPage() }
                else { self.openImageOrBars(at: point) }
            }
        }
    }

    /// 中间区域点中图片（画廊图/正文大图）全屏查看，否则呼出工具栏
    private func openImageOrBars(at point: CGPoint) {
        guard waiting == nil, !turning, current?.ready == true else { showBars = true; return }
        script("return window.__reader.imageAt(x, y);",
               ["x": Double(point.x), "y": Double(point.y)]) { [weak self] info in
            guard let self else { return }
            guard let src = info?["src"] as? String,
                  let url = URL(string: src),
                  let data = try? Data(contentsOf: self.book.rootURL.appendingPathComponent(
                      String(url.path.drop(while: { $0 == "/" })).removingPercentEncoding ?? "")) else {
                self.showBars = true
                return
            }
            self.imagePreview = ImagePreview(data: data, caption: info?["caption"] as? String ?? "")
        }
    }
    @objc func swiped(_ gesture: UISwipeGestureRecognizer) {
        session.activity()
        if selecting { return }
        showBars = false
        dismissOverlay()
        let direction = gesture.direction == .left ? 1 : -1
        if busy {
            if direction > 0 { nextPage() } else { previousPage() }
        } else {
            act(at: gesture.location(in: container), direction: direction, hitTest: false)
        }
    }
}

extension ReaderEngine: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 菜单、手柄、气泡上的触摸不算翻页
        !(touch.view?.isDescendant(of: overlay) ?? false)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
