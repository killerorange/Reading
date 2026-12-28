import UIKit

/// 盖在页面上的原生层：选区、手柄、菜单、脚注气泡。只拦截自己控件上的触摸。
@MainActor
final class ReaderOverlayView: UIView {
    var onDragHandle: ((_ isStart: Bool, _ finger: CGPoint, _ phase: UIGestureRecognizer.State) -> Void)?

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
        subviews.contains { !$0.isHidden && $0.alpha > 0.01 && $0.frame.contains(point) }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view as? SelectionHandle else { return }
        onDragHandle?(handle.isStart, gesture.location(in: self), gesture.state)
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

    func showSelection(_ rects: [CGRect], hasStart: Bool, hasEnd: Bool) {
        guard let first = rects.first, let last = rects.last else { return clearSelection() }
        let path = UIBezierPath()
        rects.forEach { path.append(UIBezierPath(rect: $0)) }
        selectionLayer.path = path.cgPath
        if hasStart { startHandle.place(x: first.minX, lineTop: first.minY, lineHeight: first.height) }
        if hasEnd { endHandle.place(x: last.maxX, lineTop: last.minY, lineHeight: last.height) }
        // 端点在别的页时只变透明，不隐藏，正在进行的拖动不会中断
        startHandle.isHidden = false
        endHandle.isHidden = false
        startHandle.alpha = hasStart ? 1 : 0.011
        endHandle.alpha = hasEnd ? 1 : 0.011
    }

    // MARK: - 菜单

    /// 一行紧凑的浮动条，出现在 target 上方，放不下则在下方
    func showMenu(_ buttons: [UIButton], near target: CGRect) {
        hideMenu()
        let row = UIStackView(arrangedSubviews: buttons)
        row.alignment = .center
        row.spacing = 2
        let size = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let width = size.width + 12, height = size.height + 4
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        card.layer.cornerRadius = height / 2
        card.clipsToBounds = true
        var y = target.minY - height - 20
        if y < safeAreaInsets.top + 8 { y = min(target.maxY + 20, bounds.height - height - 40) }
        let x = min(max(8, target.midX - width / 2), bounds.width - width - 8)
        card.frame = CGRect(x: x, y: y, width: width, height: height)
        row.frame = CGRect(x: 6, y: 2, width: size.width, height: size.height)
        card.contentView.addSubview(row)
        addSubview(card)
        menu = card
    }

    static func textButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: UIFont.systemFont(ofSize: 14),
        ]))
        config.baseForegroundColor = .label
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    }

    static func iconButton(_ icon: String, label: String, color: UIColor = .label,
                           size: CGFloat = 14, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: icon)
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: size)
        config.baseForegroundColor = color
        config.contentInsets = .zero
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        button.accessibilityLabel = label
        return button
    }

    static func styleButton(_ style: MarkStyle, selected: Bool, action: @escaping () -> Void) -> UIButton {
        let icon = style == .underline ? "underline" : (selected ? "checkmark.circle.fill" : "circle.fill")
        return iconButton(icon, label: style.name, color: style.uiColor, action: action)
    }

    // MARK: - 脚注气泡

    func showNote(_ text: String, from anchor: CGRect, fontSize: CGFloat) {
        dismiss()
        let catcher = UIControl(frame: bounds)     // 点气泡外关闭
        catcher.addAction(UIAction { [weak self] _ in self?.dismiss() }, for: .touchUpInside)

        let width = min(bounds.width - 32, 320)
        let inset: CGFloat = 14
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = fontSize * 0.35
        let styled = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: fontSize),
            .foregroundColor: UIColor.label, .paragraphStyle: paragraph,
        ])
        // UILabel + UIScrollView 比 UITextView 创建快得多
        let textHeight = ceil(styled.boundingRect(
            with: CGSize(width: width - inset * 2, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        let fit = textHeight + inset * 2

        let below = bounds.height - anchor.maxY - safeAreaInsets.bottom - 24
        let above = anchor.minY - safeAreaInsets.top - 24
        let placeBelow = below >= min(fit, 240) || below >= above
        let height = max(44, min(fit, 280, placeBelow ? below : above))
        let x = min(max(16, anchor.midX - width / 2), bounds.width - width - 16)
        let y = placeBelow ? anchor.maxY + 12 : anchor.minY - 12 - height

        let color = UIColor.secondarySystemGroupedBackground
        let card = UIView(frame: CGRect(x: x, y: y, width: width, height: height))
        card.backgroundColor = color
        card.layer.cornerRadius = 14
        card.layer.shadowOpacity = 0.22
        card.layer.shadowRadius = 12
        card.layer.shadowOffset = CGSize(width: 0, height: 3)
        card.layer.shadowPath = UIBezierPath(roundedRect: card.bounds, cornerRadius: 14).cgPath

        let scroll = UIScrollView(frame: card.bounds)
        let label = UILabel(frame: CGRect(x: inset, y: inset, width: width - inset * 2, height: textHeight))
        label.numberOfLines = 0
        label.attributedText = styled
        scroll.addSubview(label)
        scroll.contentSize = CGSize(width: width, height: fit)
        card.addSubview(scroll)

        // 小箭头指向图标
        let tipX = min(max(anchor.midX - x, 20), width - 20)
        let arrow = UIBezierPath()
        let base: CGFloat = placeBelow ? 0.5 : height - 0.5
        arrow.move(to: CGPoint(x: tipX - 8, y: base))
        arrow.addLine(to: CGPoint(x: tipX, y: placeBelow ? -8 : height + 8))
        arrow.addLine(to: CGPoint(x: tipX + 8, y: base))
        arrow.close()
        let shape = CAShapeLayer()
        shape.path = arrow.cgPath
        shape.fillColor = color.resolvedColor(with: traitCollection).cgColor
        card.layer.addSublayer(shape)

        catcher.addSubview(card)
        addSubview(catcher)
        bubble = catcher

        card.alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: placeBelow ? -6 : 6).scaledBy(x: 0.95, y: 0.95)
        UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            card.alpha = 1
            card.transform = .identity
        }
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
