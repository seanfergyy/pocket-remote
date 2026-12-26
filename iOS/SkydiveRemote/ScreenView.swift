import SwiftUI
import UIKit

/// The Mac's picture. Pinch to zoom, two fingers to move around. With touch
/// control on, one finger works the Mac: tap clicks, drag scrolls, hold
/// right-clicks, hold then drag moves something.
struct ScreenView: UIViewRepresentable {
    let remote: Remote
    let image: UIImage
    let controlling: Bool

    func makeUIView(context: Context) -> ScreenPad { ScreenPad(remote: remote) }
    func updateUIView(_ pad: ScreenPad, context: Context) { pad.show(image, controlling: controlling) }
}

final class ScreenPad: UIView, UIGestureRecognizerDelegate {
    private let remote: Remote
    private let picture = UIImageView()
    private var controlling = false
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var lastTap: (time: TimeInterval, at: CGPoint, point: CGPoint, count: Int)?
    private var held: (at: CGPoint, point: CGPoint)?
    private var scrollStart: CGPoint?
    private let feedback = UIImpactFeedbackGenerator(style: .medium)

    init(remote: Remote) {
        self.remote = remote
        super.init(frame: .zero)
        clipsToBounds = true
        picture.contentMode = .scaleToFill
        addSubview(picture)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let one = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: self, action: #selector(moved))
        two.minimumNumberOfTouches = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holding))
        hold.minimumPressDuration = 0.45
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        two.delegate = self
        pinch.delegate = self
        [tap, one, two, hold, pinch].forEach(addGestureRecognizer)
        isAccessibilityElement = true
        accessibilityIdentifier = "macScreen"
        accessibilityLabel = "Live Mac screen"
        accessibilityTraits = [.image, .allowsDirectInteraction]
    }
    required init?(coder: NSCoder) { nil }

    func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer) -> Bool {
        first.numberOfTouches >= 2 && second.numberOfTouches >= 2
    }

    func show(_ image: UIImage, controlling: Bool) {
        picture.image = image
        self.controlling = controlling
        place()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    private func place() {
        guard let size = picture.image?.size, size.width > 0, size.height > 0, bounds.width > 0 else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height) * zoom
        let width = size.width * scale, height = size.height * scale
        let spareX = max(0, (width - bounds.width) / 2), spareY = max(0, (height - bounds.height) / 2)
        offset = CGPoint(x: min(spareX, max(-spareX, offset.x)), y: min(spareY, max(-spareY, offset.y)))
        picture.frame = CGRect(x: bounds.midX - width / 2 + offset.x, y: bounds.midY - height / 2 + offset.y,
                               width: width, height: height)
    }

    /// Position on the Mac's screen as 0...1, or nil beside the picture.
    private func locate(_ at: CGPoint) -> CGPoint? {
        let frame = picture.frame
        guard frame.width > 0, frame.contains(at) else { return nil }
        return CGPoint(x: min(1, max(0, (at.x - frame.minX) / frame.width)),
                       y: min(1, max(0, (at.y - frame.minY) / frame.height)))
    }
    private func send(_ event: InputEvent) {
        let remote = remote
        Task { await remote.input(event) }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let at = gesture.location(in: self), now = ProcessInfo.processInfo.systemUptime
        guard let point = locate(at) else { return }
        let near = lastTap.flatMap { now - $0.time < 0.42 && hypot(at.x - $0.at.x, at.y - $0.at.y) < 24 ? $0 : nil }
        // Repeat taps reuse the first position so macOS reads them as a double-click.
        let tap = (time: now, at: at, point: near?.point ?? point, count: (near?.count ?? 0) % 3 + 1)
        lastTap = tap
        if controlling {
            send(InputEvent(type: "click", x: tap.point.x, y: tap.point.y, count: tap.count))
        } else if tap.count == 2 {
            zoom(to: zoom > 1.05 ? 1 : 2.5, around: at)
        }
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let step = gesture.translation(in: self)
        guard controlling else { return move(gesture) }
        gesture.setTranslation(.zero, in: self)
        switch gesture.state {
        case .began: scrollStart = locate(gesture.location(in: self))
        case .changed: break
        default: scrollStart = nil
        }
        guard let start = scrollStart, let size = picture.image?.size, picture.frame.width > 0 else { return }
        let scale = size.width / picture.frame.width
        remote.scroll(at: start, by: CGSize(width: step.x * scale, height: step.y * scale))
    }

    @objc private func holding(_ gesture: UILongPressGestureRecognizer) {
        guard controlling else { return }
        let at = gesture.location(in: self)
        switch gesture.state {
        case .began:
            held = locate(at).map { (at, $0) }
            if held != nil { feedback.impactOccurred() }
        case .ended:
            guard let held else { return }
            if hypot(at.x - held.at.x, at.y - held.at.y) < 10 {
                send(InputEvent(type: "click", x: held.point.x, y: held.point.y, right: true))
            } else if let end = locate(at) {
                send(InputEvent(type: "drag", x: held.point.x, y: held.point.y, toX: end.x, toY: end.y))
            }
            self.held = nil
        case .cancelled, .failed: held = nil
        default: break
        }
    }

    private func move(_ gesture: UIPanGestureRecognizer) {
        let step = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        offset.x += step.x
        offset.y += step.y
        place()
    }
    @objc private func moved(_ gesture: UIPanGestureRecognizer) { move(gesture) }
    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        zoom(to: zoom * gesture.scale, around: gesture.location(in: self))
        gesture.scale = 1
    }
    private func zoom(to value: CGFloat, around at: CGPoint) {
        let next = min(6, max(1, value)), ratio = next / zoom
        let center = CGPoint(x: bounds.midX + offset.x, y: bounds.midY + offset.y)
        offset.x += (at.x - center.x) * (1 - ratio)
        offset.y += (at.y - center.y) * (1 - ratio)
        zoom = next
        place()
    }
}
