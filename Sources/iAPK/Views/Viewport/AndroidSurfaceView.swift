import SwiftUI
import UIKit

/// Renders RGBA CGImage frames directly onto a CALayer and forwards multi-stage touch events
/// mapped accurately into Android framebuffer pixel coordinates.
struct AndroidSurfaceView: UIViewRepresentable {
    let image: CGImage?
    let androidSize: CGSize
    let onTouch: (_ action: Int32, _ x: Float, _ y: Float) -> Void

    func makeUIView(context: Context) -> SurfaceHostUIView {
        let view = SurfaceHostUIView()
        view.backgroundColor = .black
        view.onTouch = onTouch
        return view
    }

    func updateUIView(_ uiView: SurfaceHostUIView, context: Context) {
        uiView.androidSize = androidSize
        uiView.onTouch = onTouch
        uiView.updateFrame(image)
    }
}

final class SurfaceHostUIView: UIView {
    var androidSize: CGSize = CGSize(width: 720, height: 1280)
    var onTouch: ((_ action: Int32, _ x: Float, _ y: Float) -> Void)?

    private let contentLayer = CALayer()
    private var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = false
        contentLayer.contentsGravity = .resize
        contentLayer.magnificationFilter = .linear
        contentLayer.minificationFilter = .linear
        layer.addSublayer(contentLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.frame = renderedRect()
        CATransaction.commit()
    }

    func updateFrame(_ cgImage: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.contents = cgImage
        contentLayer.frame = renderedRect()
        CATransaction.commit()
    }

    private func renderedRect() -> CGRect {
        guard bounds.width > 0, bounds.height > 0,
              androidSize.width > 0, androidSize.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / androidSize.width, bounds.height / androidSize.height)
        let w = androidSize.width * scale
        let h = androidSize.height * scale
        let x = (bounds.width - w) * 0.5
        let y = (bounds.height - h) * 0.5
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func mappedPoint(for touch: UITouch) -> (Float, Float)? {
        let rect = renderedRect()
        guard rect.width > 0, rect.height > 0 else { return nil }
        let pt = touch.location(in: self)
        let nx = min(max((pt.x - rect.minX) / rect.width, 0), 1)
        let ny = min(max((pt.y - rect.minY) / rect.height, 0), 1)
        return (Float(nx * androidSize.width), Float(ny * androidSize.height))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first, let (x, y) = mappedPoint(for: touch) else { return }
        activeTouch = touch
        onTouch?(0, x, y)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active), let (x, y) = mappedPoint(for: active) else { return }
        onTouch?(2, x, y)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        if let (x, y) = mappedPoint(for: active) {
            onTouch?(1, x, y)
        }
        activeTouch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let active = activeTouch, touches.contains(active) else { return }
        if let (x, y) = mappedPoint(for: active) {
            onTouch?(3, x, y)
        }
        activeTouch = nil
    }
}
