import UIKit

/// 阅读页的原生容器：放网页和覆盖层，尺寸变化时通知引擎。
final class ReaderContainerView: UIView {
    var onResize: (() -> Void)?
    private var lastSize = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.size != lastSize else { return }
        lastSize = bounds.size
        onResize?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }
}
