import AppKit
import QuartzCore

/// Material Design 3 Emphasized motion tokens and reusable CoreAnimation helpers.
@MainActor
enum MD3Motion {
    static let emphasizedDecelerate = CAMediaTimingFunction(controlPoints: 0.05, 0.7, 0.1, 1.0)
    static let emphasizedAccelerate = CAMediaTimingFunction(controlPoints: 0.3, 0.0, 0.8, 0.15)
    static let standard = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.0, 1.0)

    /// Shifts a layer's anchorPoint to (0.5, 0.5) while preserving its visual frame.
    /// AppKit view layers default to (0, 0), so scale/rotation would otherwise pivot
    /// around the bottom-left corner.
    static func ensureCenteredAnchor(for layer: CALayer) {
        guard layer.bounds.width > 0, layer.bounds.height > 0 else { return }
        let target = CGPoint(x: 0.5, y: 0.5)
        guard layer.anchorPoint != target else { return }
        let old = layer.anchorPoint
        let dx = (target.x - old.x) * layer.bounds.width
        let dy = (target.y - old.y) * layer.bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.anchorPoint = target
        layer.position = CGPoint(x: layer.position.x + dx, y: layer.position.y + dy)
        CATransaction.commit()
    }

    /// Applies tactile press scale down and spring release back to 1.0.
    static func animatePress(_ view: NSView, pressed: Bool, scale: CGFloat = 0.965) {
        guard let layer = view.layer, layer.bounds.width > 0, layer.bounds.height > 0 else { return }
        ensureCenteredAnchor(for: layer)
        layer.removeAnimation(forKey: "md3PressScale")
        if pressed {
            let anim = CABasicAnimation(keyPath: "transform.scale")
            anim.fromValue = layer.presentation()?.value(forKeyPath: "transform.scale") ?? 1.0
            anim.toValue = scale
            anim.duration = 0.10
            anim.timingFunction = standard
            layer.transform = CATransform3DMakeScale(scale, scale, 1)
            layer.add(anim, forKey: "md3PressScale")
        } else {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            spring.fromValue = layer.presentation()?.value(forKeyPath: "transform.scale") ?? scale
            spring.toValue = 1.0
            spring.stiffness = 420
            spring.damping = 26
            spring.mass = 0.9
            spring.duration = spring.settlingDuration
            layer.transform = CATransform3DIdentity
            layer.add(spring, forKey: "md3PressScale")
        }
    }

    /// Bouncy pop-in for checkmarks, radio dots, and badges.
    static func animatePopIn(_ view: NSView, fromScale: CGFloat = 0.35) {
        guard let layer = view.layer, layer.bounds.width > 0, layer.bounds.height > 0 else { return }
        ensureCenteredAnchor(for: layer)
        let spring = CASpringAnimation(keyPath: "transform.scale")
        spring.fromValue = fromScale
        spring.toValue = 1.0
        spring.stiffness = 480
        spring.damping = 24
        spring.mass = 0.85
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "md3PopIn")
    }

    /// Smoothly transitions a layer's background color.
    static func animateBackgroundColor(_ layer: CALayer?, to color: CGColor, duration: CFTimeInterval = 0.16) {
        guard let layer else { return }
        let fromColor = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        if let fromColor, fromColor == color { return }
        let anim = CABasicAnimation(keyPath: "backgroundColor")
        anim.fromValue = fromColor
        anim.toValue = color
        anim.duration = duration
        anim.timingFunction = standard
        layer.backgroundColor = color
        layer.add(anim, forKey: "md3BgFade")
    }
}
