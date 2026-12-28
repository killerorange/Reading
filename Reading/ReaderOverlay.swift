import UIKit

/// 盖在页面上的原生层：选区、手柄、菜单、脚注气泡。只拦截自己控件上的触摸。
@MainActor
final class ReaderOverlayView: UIView {
    var onDragHandle: ((_ isStart: Bool, _ point: CGPoint, _ ended: Bool) -> Void)?

    private let selectionLayer = CAShapeLayer()
    private let startHandle = SelectionHandle(isStart: true)
    private let endHandle = SelectionHandle(isStart: false)
    private var menu: UIView?
    private var bubble: UIView?

    var hasContent: Bool { menu != nil || bubble != nil || !startHandle.isHidden }

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        selectionLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.28).cgColor
        layer.addSublayer(selectionLayer)
        for handle in [startHandle, endHandle] {
            handle.isHidden = true
            addSubview(handle)
            handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panned(_:))))
        }
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        subviews.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view as? SelectionHandle else { return }
        var point = gesture.location(in: self)
        point.y += handle.isStart ? 16 : -16      // 手指在手柄上，取文字行中部
        let ended = gesture.state == .ended || gesture.state == .cancelled
        onDragHandle?(handle.isStart, point, ended)
    }

    func dismiss() {
        clearSelection()
        menu?.removeFromSuperview()
        menu = nil
        bubble?.removeFromSuperview()
        bubble = nil
    }

    func clearSelection() {
        selectionLayer.path = nil
        startHandle.isHidden = true
        endHandle.isHidden = true
    }

    func hideMenu() {
        menu?.removeFromSuperview()
        menu = nil
    }

    func showSelection(_ rects: [CGRect]) {
        guard let first = rects.first, let last = rects.last else { return clearSelection() }
        let path = UIBezierPath()
        rects.forEach { path.append(UIBezierPath(rect: $0)) }
        selectionLayer.path = path.cgPath
        startHandle.place(x: first.minX, lineTop: first.minY, lineHeight: first.height)
        endHandle.place(x: last.maxX, lineTop: last.minY, lineHeight: last.height)
        startHandle.isHidden = false
        endHandle.isHidden = false
    }

    // MARK: - 菜单

    /// 多行按钮菜单，出现在 target 上方，放不下则在下方
    func showMenu(_ rows: [[UIButton]], near target: CGRect) {
        hideMenu()
        let column = UIStackView(arrangedSubviews: rows.map { row in
            let stack = UIStackView(arrangedSubviews: row)
            stack.spacing = 4
            stack.alignment = .center
            stack.distribution = .equalSpacing
            return stack
        })
        column.axis = .vertical
        column.spacing = 4
        let size = column.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        card.layer.cornerRadius = 14
        card.clipsToBounds = true
        let width = size.width + 16, height = size.height + 12
        var y = target.minY - height - 24
        if y < safeAreaInsets.top + 8 { y = min(target.maxY + 24, bounds.height - height - 40) }
        let x = min(max(8, target.midX - width / 2), bounds.width - width - 8)
        card.frame = CGRect(x: x, y: y, width: width, height: height)
        column.frame = CGRect(x: 8, y: 6, width: size.width, height: size.height)
        card.contentView.addSubview(column)
        addSubview(card)
        menu = card
    }

    static func textButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    }

    static func styleButton(_ style: MarkStyle, selected: Bool, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        if style == .underline {
            config.image = UIImage(systemName: "underline")
            config.baseForegroundColor = style.uiColor
        } else {
            config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : "circle.fill")
            config.baseForegroundColor = style.uiColor
        }
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 24)
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.accessibilityLabel = style.name
        return button
    }

    // MARK: - 脚注气泡

    func showNote(_ text: String, from anchor: CGRect) {
        dismiss()
        let catcher = UIControl(frame: bounds)     // 点气泡外关闭
        catcher.addAction(UIAction { [weak self] _ in self?.dismiss() }, for: .touchUpInside)

        let width = min(bounds.width - 32, 340)
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        view.attributedText = NSAttributedString(string: text, attributes: [
            .font: UIFont(name: "Songti SC", size: 15) ?? UIFont.systemFont(ofSize: 15),
            .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ])
        let fit = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height

        let below = bounds.height - anchor.maxY - safeAreaInsets.bottom - 24
        let above = anchor.minY - safeAreaInsets.top - 24
        let placeBelow = below >= min(fit, 240) || below >= above
        let height = max(60, min(fit, 300, placeBelow ? below : above))
        let x = min(max(16, anchor.midX - width / 2), bounds.width - width - 16)
        let y = placeBelow ? anchor.maxY + 12 : anchor.minY - 12 - height

        let color = UIColor.secondarySystemGroupedBackground
        let card = UIView(frame: CGRect(x: x, y: y, width: width, height: height))
        card.backgroundColor = color
        card.layer.cornerRadius = 16
        card.layer.shadowOpacity = 0.25
        card.layer.shadowRadius = 14
        card.layer.shadowOffset = CGSize(width: 0, height: 4)
        view.frame = card.bounds
        card.addSubview(view)

        // 小箭头指向图标
        let tipX = min(max(anchor.midX - x, 20), width - 20)
        let arrow = UIBezierPath()
        let base: CGFloat = placeBelow ? 0.5 : height - 0.5
        arrow.move(to: CGPoint(x: tipX - 9, y: base))
        arrow.addLine(to: CGPoint(x: tipX, y: placeBelow ? -9 : height + 9))
        arrow.addLine(to: CGPoint(x: tipX + 9, y: base))
        arrow.close()
        let shape = CAShapeLayer()
        shape.path = arrow.cgPath
        shape.fillColor = color.resolvedColor(with: traitCollection).cgColor
        card.layer.addSublayer(shape)

        catcher.addSubview(card)
        addSubview(catcher)
        bubble = catcher
    }
}

@MainActor
private final class SelectionHandle: UIView {
    let isStart: Bool
    private let bar = UIView()
    private let dot = UIView()

    init(isStart: Bool) {
        self.isStart = isStart
        super.init(frame: .zero)
        bar.backgroundColor = .systemBlue
        dot.backgroundColor = .systemBlue
        dot.layer.cornerRadius = 6
        addSubview(bar)
        addSubview(dot)
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    /// 触摸区 36pt 宽，比可见部分大
    func place(x: CGFloat, lineTop: CGFloat, lineHeight: CGFloat) {
        frame = CGRect(x: x - 18, y: lineTop - 14, width: 36, height: lineHeight + 28)
        bar.frame = CGRect(x: 17, y: 14, width: 2, height: lineHeight)
        dot.frame = CGRect(x: 12, y: isStart ? 2 : lineHeight + 14, width: 12, height: 12)
    }
}
