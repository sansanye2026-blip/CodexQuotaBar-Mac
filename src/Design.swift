import AppKit
import QuartzCore

// A single native backdrop per window. Drawing text on a separate layer keeps
// appearance changes independent of the adaptive tint of the underlying glass.
final class GlassHost: NSView {
    let body: NSView
    private let radius: CGFloat
    private var backdrop: NSView?
    private var accessObserver: NSObjectProtocol?
    init(_ content: NSView, radius: CGFloat) {
        self.body = content
        self.radius = radius
        super.init(frame: content.bounds)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        install()
        accessObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.install()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let accessObserver { NSWorkspace.shared.notificationCenter.removeObserver(accessObserver) } }
    private func install() {
        backdrop?.removeFromSuperview()
        backdrop = nil
        func refresh(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(refresh)
        }
        refresh(body)
        guard !Ink.solid else { return }
        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: bounds)
            glass.style = .regular
            glass.cornerRadius = radius
            background = glass
        } else {
            let blur = NSVisualEffectView(frame: bounds)
            blur.blendingMode = .behindWindow
            blur.material = .popover
            blur.state = .active
            background = blur
        }
        background.autoresizingMask = [.width, .height]
        backdrop = background
        addSubview(background, positioned: .below, relativeTo: body)
    }
}
enum Ink {
    static var contrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
    static var solid: Bool { contrast || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    static var motion: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func dark(_ view: NSView) -> Bool { view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    static func rgb(_ n: Int, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(n >> 16 & 255) / 255, green: CGFloat(n >> 8 & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: a)
    }
    static func main(_ d: Bool) -> NSColor { rgb(d ? 0xFAFAFC : 0x141519) }
    static func sub(_ d: Bool) -> NSColor { contrast ? main(d) : rgb(d ? 0xB0B5BC : 0x60656F) }
    static func line(_ d: Bool) -> NSColor { main(d).withAlphaComponent(contrast ? 0.4 : d ? 0.14 : 0.108) }
    static func blue(_ d: Bool) -> NSColor { rgb(d ? 0x88BEFF : 0x105BD3) }
    static func gold(_ d: Bool) -> NSColor { rgb(d ? 0xFFCC73 : 0x995800) }
    static func green(_ d: Bool) -> NSColor { rgb(d ? 0x6DE2BA : 0x007455) }
    static func surface(_ bounds: NSRect, dark d: Bool, radius: CGFloat, tile: Bool = false) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.45, dy: 0.45), xRadius: radius, yRadius: radius)
        let opaque = solid
        let top = rgb(d ? (tile ? 0x202734 : 0x1A1C21) : (tile ? 0xF1F7FF : 0xFBFCFF), opaque ? 1 : 0.96)
        let mid = rgb(d ? 0x17181B : 0xFFFFFF, opaque ? 1 : (tile ? 0.89 : 0.965))
        let base = rgb(d ? 0x131519 : 0xF8FAFD, opaque ? 1 : (tile ? 0.73 : 0.81))
        NSGradient(colors: [top, mid, base])?.draw(in: path, angle: 90)
        path.lineWidth = contrast ? 1.5 : 0.85
        (contrast ? sub(d) : d ? NSColor.white.withAlphaComponent(0.19) : rgb(0x1B3A5C, 0.15)).setStroke()
        path.stroke()
        guard !opaque else { return }
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        let inset = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.2, dy: 1.2), xRadius: radius - 1, yRadius: radius - 1)
        NSRect(x: 0, y: 0, width: bounds.width, height: radius).clip()
        NSColor.white.withAlphaComponent(d ? 0.065 : 0.78).setStroke()
        inset.lineWidth = 0.8
        inset.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
    static func text(
        _ str: String, _ rect: NSRect, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular,
        _ align: NSTextAlignment = .left, digits: Bool = false
    ) {
        guard rect.width > 0, !str.isEmpty else { return }
        let p = NSMutableParagraphStyle()
        p.alignment = align
        p.lineBreakMode = .byTruncatingTail
        let font =
            digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let h = ceil(font.ascender - font.descender + font.leading)
        (str as NSString).draw(
            in: NSRect(x: rect.minX, y: floor(rect.midY - h / 2), width: rect.width, height: h + 3),
            withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }
    static func icon(_ name: String, _ rect: NSRect, _ color: NSColor, _ weight: NSFont.Weight = .medium) {
        guard rect.width > 0,
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: max(13, rect.height), weight: weight))?
                .withSymbolConfiguration(.init(paletteColors: [color]))
        else { return }
        let factor = min(rect.width / image.size.width, rect.height / image.size.height)
        let w = image.size.width * factor
        let h = image.size.height * factor
        image.draw(
            in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h), from: .zero, operation: .sourceOver,
            fraction: 1, respectFlipped: true, hints: nil)
    }
    static func ring(_ rect: NSRect, percent: Int?, color: NSColor, dark d: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let thickness = max(2.5, min(7, rect.width * 0.121))
        let r = (min(rect.width, rect.height) - thickness) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineWidth(thickness)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(color.withAlphaComponent(d ? 0.23 : 0.16).cgColor)
        ctx.strokeEllipse(in: NSRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        guard let value = percent, value > 0 else { return }
        let start = -CGFloat.pi / 2
        ctx.addArc(
            center: center, radius: r, startAngle: start, endAngle: start + .pi * 2 * min(1, CGFloat(value) / 100), clockwise: false)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        let glow = color.blended(withFraction: 0.28, of: .white) ?? color
        NSGradient(starting: color, ending: glow)?.draw(in: rect, angle: 65)
    }
    static func slide(_ view: NSView, by: CGFloat) {
        guard motion, view.window?.isVisible == true, let layer = view.layer else { return }
        let pos = CABasicAnimation(keyPath: "transform.translation.x")
        pos.fromValue = by
        pos.toValue = 0
        pos.duration = 0.24
        pos.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 0.8, 0.25, 1)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.42
        fade.toValue = 1
        fade.duration = 0.16
        layer.add(pos, forKey: "page.position")
        layer.add(fade, forKey: "page.fade")
    }
}

// Keep large translucent views at the window's native resolution. AppKit's
// automatic accelerated drawing can keep a large Metal renderer alive after a
// second full-panel invalidation. Only replace the content of this layer;
// the glass backdrop, controls and all Core Animation transforms stay live.
class PanelArtwork: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }
    override func updateLayer() {
        guard let layer, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? layer.contentsScale
        let w = Int(ceil(bounds.width * scale)), h = Int(ceil(bounds.height * scale))
        let screenColor = window?.colorSpace?.cgColorSpace
        guard let color = screenColor?.model == .rgb ? screenColor : CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: 0, space: color,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance { paintLayer() }
        NSGraphicsContext.restoreGraphicsState()
        layer.contentsScale = scale
        layer.contents = context.makeImage()
    }
    // Printing and cacheDisplay can request a direct draw without a window.
    final override func draw(_ dirtyRect: NSRect) { paintLayer() }
    func paintLayer() {}
}
