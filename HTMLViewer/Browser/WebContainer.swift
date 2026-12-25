import SwiftUI
import UIKit.UIGestureRecognizerSubclass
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
        didSet {
            guard cornerHoldEnabled != oldValue else { return }
            press.isEnabled = cornerHoldEnabled
            if !cornerHoldEnabled { stopHold() }
        }
    }

    private weak var current: WKWebView?
    private let press = TouchObserver()
    private let ring = CAShapeLayer()
    private var timer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBackground
        // The page still gets the touch; this recognizer only listens in.
        press.cancelsTouchesInView = false
        press.delaysTouchesEnded = false
        press.delegate = self
        press.isEnabled = false
        press.onBegan = { [weak self] in self?.startHold() }
        press.onMoved = { [weak self] point in
            guard let self, !self.cornerRect.insetBy(dx: -30, dy: -30).contains(point) else { return }
            self.stopHold()
        }
        press.onEnded = { [weak self] in self?.stopHold() }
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

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        cornerRect.contains(touch.location(in: self))
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    private func startHold() {
        stopHold()
        // A plain tap should not flash the ring.
        let delay = 0.25
        showRing(after: delay, duration: max(0.1, holdSeconds - delay))
        let timer = Timer(timeInterval: holdSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopHold()
                // The page saw a long press too, and may have selected a word.
                self?.current?.evaluateJavaScript("getSelection().removeAllRanges()", completionHandler: nil)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self?.onCornerHold()
            }
        }
        // Common modes: the page may be scrolling under the finger.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func showRing(after delay: Double, duration: Double) {
        let center = CGPoint(x: cornerRect.midX, y: cornerRect.maxY + 24)
        ring.path = UIBezierPath(arcCenter: center, radius: 22, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
        ring.isHidden = false
        layer.addSublayer(ring)
        let start = ring.convertTime(CACurrentMediaTime(), from: nil) + delay

        let progress = CABasicAnimation(keyPath: "strokeEnd")
        progress.fromValue = 0
        progress.toValue = 1
        progress.duration = duration
        let appear = CABasicAnimation(keyPath: "opacity")
        appear.fromValue = 0
        appear.toValue = 1
        appear.duration = 0.1
        for (key, animation) in [("progress", progress), ("appear", appear)] {
            animation.beginTime = start
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            ring.add(animation, forKey: key)
        }
    }

    private func stopHold() {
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

/// Reports raw touches and never recognizes anything. WebKit makes ordinary recognizers wait until the page has
/// handled a touch, which for a long press means until the finger is lifted.
private final class TouchObserver: UIGestureRecognizer {
    var onBegan: () -> Void = {}
    var onMoved: (CGPoint) -> Void = { _ in }
    var onEnded: () -> Void = {}
    private weak var touch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        onBegan()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch, touches.contains(touch) { onMoved(touch.location(in: view)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }

    private func finish(_ touches: Set<UITouch>) {
        guard let touch, touches.contains(touch) else { return }
        self.touch = nil
        onEnded()
        state = .failed
    }

    override func reset() {
        super.reset()
        if touch != nil { onEnded() }
        touch = nil
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}
