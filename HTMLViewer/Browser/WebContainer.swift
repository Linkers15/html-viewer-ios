import SwiftUI
import WebKit

/// Hosts the selected tab's web view, and watches the top-right corner in fullscreen mode.
struct WebContainer: UIViewRepresentable {
    var webView: WKWebView?
    var cornerHoldEnabled: Bool
    var holdSeconds: Double
    var onCornerHold: () -> Void

    func makeUIView(context: Context) -> WebContainerView { WebContainerView() }

    func updateUIView(_ view: WebContainerView, context: Context) {
        view.show(webView)
        view.cornerHoldEnabled = cornerHoldEnabled
        view.holdSeconds = holdSeconds
        view.onCornerHold = onCornerHold
    }
}

final class WebContainerView: UIView, UIGestureRecognizerDelegate {
    var holdSeconds = 2.0
    var onCornerHold: () -> Void = {}
    var cornerHoldEnabled = false {
        didSet { press.isEnabled = cornerHoldEnabled }
    }

    private weak var current: WKWebView?
    private let press = UILongPressGestureRecognizer()
    private let ring = CAShapeLayer()
    private var timer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        // The page still gets the touch; this recognizer only listens in.
        press.minimumPressDuration = 0.25
        press.allowableMovement = 24
        press.cancelsTouchesInView = false
        press.delaysTouchesEnded = false
        press.delegate = self
        press.isEnabled = false
        press.addTarget(self, action: #selector(pressChanged))
        addGestureRecognizer(press)

        ring.fillColor = UIColor.black.withAlphaComponent(0.45).cgColor
        ring.strokeColor = UIColor.white.cgColor
        ring.lineWidth = 4
        ring.lineCap = .round
        ring.strokeEnd = 0
        ring.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ webView: WKWebView?) {
        guard webView !== current || webView?.superview !== self else { return }
        if current !== webView, current?.superview === self { current?.removeFromSuperview() }
        current = webView
        guard let webView else { return }
        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        insertSubview(webView, at: 0)
    }

    // MARK: Corner hold

    private var cornerRect: CGRect {
        let height = safeAreaInsets.top + 64
        return CGRect(x: bounds.width - safeAreaInsets.right - 88, y: 0, width: 88 + safeAreaInsets.right, height: height)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        recognizer !== press || cornerHoldEnabled
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        cornerRect.contains(touch.location(in: self))
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func pressChanged() {
        switch press.state {
        case .began:
            startRing()
        case .changed:
            if !cornerRect.insetBy(dx: -30, dy: -30).contains(press.location(in: self)) { stopRing() }
        default:
            stopRing()
        }
    }

    private func startRing() {
        let remaining = max(0.1, holdSeconds - press.minimumPressDuration)
        let center = CGPoint(x: cornerRect.midX, y: cornerRect.maxY + 24)
        ring.path = UIBezierPath(arcCenter: center, radius: 22, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        ring.isHidden = false
        layer.addSublayer(ring)
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = remaining
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        ring.add(animation, forKey: "progress")

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopRing()
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self?.onCornerHold()
            }
        }
    }

    private func stopRing() {
        timer?.invalidate()
        timer = nil
        ring.removeAllAnimations()
        ring.isHidden = true
    }

    /// VoiceOver's two-finger scrub opens the same menu.
    override func accessibilityPerformEscape() -> Bool {
        guard cornerHoldEnabled else { return false }
        onCornerHold()
        return true
    }
}
