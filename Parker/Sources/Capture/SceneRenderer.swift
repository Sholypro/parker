import Cocoa
import CoreImage
import Metal

/// Draws one frame of the finished video: background, screen (cropped, framed, zoomed, with its
/// shapes), camera, shortcuts and captions. Used by the live preview and by the export, so what
/// is seen in the editor is what is written.
final class SceneRenderer {
    static let shared = SceneRenderer()

    /// GPU context without color management: pixels are copied as they are (the screen already
    /// is in the video's color space), which removes two full-frame conversions per frame.
    let context: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .cacheIntermediates: false,
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    static let raw: [CIImageOption: Any] = [.colorSpace: NSNull()]

    // MARK: Sprites (masks, shadows, texts…) drawn once with Core Graphics, then reused

    private var sprites: [String: CIImage] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    /// `draw` works in pixels with the origin at the top left.
    private func sprite(_ key: String, _ size: CGSize, _ draw: (CGContext, CGSize) -> Void) -> CIImage {
        let w = max(1, Int(size.width.rounded(.up))), h = max(1, Int(size.height.rounded(.up)))
        let name = "\(key)|\(w)x\(h)"
        lock.lock()
        if let hit = sprites[name] { lock.unlock(); return hit }
        lock.unlock()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .empty() }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        draw(ctx, CGSize(width: w, height: h))
        guard let image = ctx.makeImage() else { return .empty() }
        let result = CIImage(cgImage: image, options: Self.raw)
        lock.lock()
        sprites[name] = result
        order.append(name)
        if order.count > 40 { sprites[order.removeFirst()] = nil }
        lock.unlock()
        return result
    }

    /// Top-left rectangle to Core Image's bottom-left space.
    private func flip(_ r: CGRect, _ H: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height)
    }

    /// Stretches a sprite over `rect` (Core Image space).
    private func lay(_ image: CIImage, over rect: CGRect) -> CIImage {
        let e = image.extent
        guard e.width > 0, e.height > 0, !e.isInfinite else { return image }
        return image.transformed(by: CGAffineTransform(scaleX: rect.width / e.width, y: rect.height / e.height)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY)))
    }

    /// Fills `rect` with the `part` of `image` (aspect fill, centered), without soft edges.
    private func fill(_ image: CIImage, part: CGRect, rect: CGRect, mirrored: Bool = false) -> CIImage {
        guard part.width > 0, part.height > 0, rect.width > 0.5, rect.height > 0.5 else { return .empty() }
        let k = max(rect.width / part.width, rect.height / part.height)
        let t = CGAffineTransform(translationX: -part.midX, y: -part.midY)
            .concatenating(CGAffineTransform(scaleX: mirrored ? -k : k, y: k))
            .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
        return image.clampedToExtent().transformed(by: t).cropped(to: rect)
    }

    private func masked(_ image: CIImage, _ mask: CIImage) -> CIImage {
        image.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: mask])
    }

    private func faded(_ image: CIImage, _ alpha: CGFloat) -> CIImage {
        guard alpha < 0.999 else { return image }
        // The filter works on unpremultiplied colors: only the alpha changes
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
    }

    /// Rounded rectangle, with the softer "squircle" corners when `smooth`.
    static func path(_ r: CGRect, _ radius: CGFloat, smooth: Bool) -> CGPath {
        let limit = min(r.width, r.height) / 2
        let c = min(max(0, radius), limit)
        guard smooth, c > 0.5 else { return CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil) }
        let p = min(c * 1.45, limit), k = p * 0.27
        let path = CGMutablePath()
        path.move(to: CGPoint(x: r.minX + p, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX - p, y: r.minY))
        path.addCurve(to: CGPoint(x: r.maxX, y: r.minY + p), control1: CGPoint(x: r.maxX - k, y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + k))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY - p))
        path.addCurve(to: CGPoint(x: r.maxX - p, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - k), control2: CGPoint(x: r.maxX - k, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX + p, y: r.maxY))
        path.addCurve(to: CGPoint(x: r.minX, y: r.maxY - p), control1: CGPoint(x: r.minX + k, y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - k))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY + p))
        path.addCurve(to: CGPoint(x: r.minX + p, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + k), control2: CGPoint(x: r.minX + k, y: r.minY))
        path.closeSubpath()
        return path
    }

    private func maskSprite(_ size: CGSize, _ corner: CGFloat, smooth: Bool) -> CIImage {
        sprite("mask \(Int(corner * 4)) \(smooth)", size) { ctx, s in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.addPath(Self.path(CGRect(origin: .zero, size: s), corner, smooth: smooth))
            ctx.fillPath()
        }
    }

    /// Soft shadow of a rounded rectangle, drawn small and stretched. Returns it in place.
    private func shadow(of rect: CGRect, corner: CGFloat, smooth: Bool, strength: CGFloat) -> CIImage {
        let side = min(rect.width, rect.height)
        let spread = side * 0.12
        let q = min(1, 480 / max(rect.width, rect.height))
        let size = CGSize(width: (rect.width + spread * 2) * q, height: (rect.height + spread * 2) * q)
        let image = sprite("shadow \(Int(corner * q * 4)) \(smooth) \(Int(strength * 100))", size) { ctx, s in
            let m = spread * q
            let box = CGRect(x: m, y: m, width: s.width - m * 2, height: s.height - m * 2)
            // CGContext shadows ignore the flip: a negative y goes down
            ctx.setShadow(offset: CGSize(width: 0, height: -m * 0.25), blur: m * 0.9, color: CGColor(gray: 0, alpha: 0.75 * strength))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.addPath(Self.path(box, corner * q, smooth: smooth))
            ctx.fillPath()
        }
        return lay(image, over: rect.insetBy(dx: -spread, dy: -spread))
    }

    // MARK: Backgrounds

    struct Palette { let base: RGB; let blobs: [(RGB, CGFloat, CGFloat, CGFloat)] }
    /// Backgrounds made for Parker: a dark or bright base with three soft lights.
    static let wallpapers: [Palette] = [
        Palette(base: RGB(hex: 0x111827), blobs: [(RGB(hex: 0x2F54F6), 0.15, 0.2, 0.8), (RGB(hex: 0x7C5CFF), 0.85, 0.3, 0.7), (RGB(hex: 0x1FB6FF), 0.6, 1.0, 0.6)]),
        Palette(base: RGB(hex: 0x2F54F6), blobs: [(RGB(hex: 0x8FA8FF), 0.1, 0.1, 0.7), (RGB(hex: 0x1B2FA8), 0.9, 0.9, 0.9), (RGB(hex: 0x6D8BFF), 0.8, 0.1, 0.5)]),
        Palette(base: RGB(hex: 0xFFC729), blobs: [(RGB(hex: 0xFF8A3D), 0.9, 0.9, 0.9), (RGB(hex: 0xFFE48A), 0.2, 0.1, 0.7), (RGB(hex: 0xFF5D5D), 1.0, 0.3, 0.5)]),
        Palette(base: RGB(hex: 0x2A1747), blobs: [(RGB(hex: 0xFF5C8A), 0.9, 0.85, 0.8), (RGB(hex: 0x7C3AED), 0.2, 0.2, 0.8), (RGB(hex: 0xFFB36B), 0.7, 1.05, 0.5)]),
        Palette(base: RGB(hex: 0x06302B), blobs: [(RGB(hex: 0x14B88A), 0.15, 0.85, 0.8), (RGB(hex: 0x0B6E8F), 0.85, 0.15, 0.8), (RGB(hex: 0xA6F0C6), 0.0, 0.0, 0.4)]),
        Palette(base: RGB(hex: 0xEAF0FF), blobs: [(RGB(hex: 0xB9CBFF), 0.1, 0.9, 0.8), (RGB(hex: 0xFFD9E8), 0.9, 0.2, 0.7), (RGB(hex: 0xFFFFFF), 0.5, 0.4, 0.5)]),
        Palette(base: RGB(hex: 0x0B0D12), blobs: [(RGB(hex: 0x2A3042), 0.2, 0.1, 0.8), (RGB(hex: 0x1B2439), 0.9, 0.9, 0.8), (RGB(hex: 0x3B4763), 0.7, 0.2, 0.35)]),
        Palette(base: RGB(hex: 0xF6EBDD), blobs: [(RGB(hex: 0xF2B8A0), 0.9, 0.9, 0.8), (RGB(hex: 0xFFFFFF), 0.2, 0.2, 0.6), (RGB(hex: 0xE7C98B), 0.1, 1.0, 0.6)]),
    ]
    static let gradients: [(RGB, RGB)] = [
        (RGB(hex: 0x2F54F6), RGB(hex: 0x9B6BFF)), (RGB(hex: 0x111827), RGB(hex: 0x2F54F6)), (RGB(hex: 0xFFC729), RGB(hex: 0xFF6B4A)),
        (RGB(hex: 0xFF5C8A), RGB(hex: 0x7C3AED)), (RGB(hex: 0x14B88A), RGB(hex: 0x0B6E8F)), (RGB(hex: 0x8FD3FF), RGB(hex: 0xE3C7FF)),
        (RGB(hex: 0x3B4763), RGB(hex: 0x111827)), (RGB(hex: 0xF6EBDD), RGB(hex: 0xF2B8A0)),
    ]

    private func blobs(_ palette: Palette, _ canvas: CGRect, time: Double?) -> CIImage {
        var image = CIImage(color: palette.base.ci()).cropped(to: canvas)
        let long = max(canvas.width, canvas.height)
        for (i, blob) in palette.blobs.enumerated() {
            var x = blob.1, y = blob.2
            if let time {
                let phase = Double(i) * 2.1
                x += 0.22 * CGFloat(sin(time * 0.55 + phase))
                y += 0.22 * CGFloat(cos(time * 0.43 + phase * 1.3))
            }
            guard let light = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: canvas.width * x, y: canvas.height * (1 - y)),
                "inputRadius0": 0, "inputRadius1": long * blob.3,
                "inputColor0": blob.0.ci(0.95), "inputColor1": blob.0.ci(0),
            ])?.outputImage?.cropped(to: canvas) else { continue }
            image = light.composited(over: image)
        }
        return image
    }

    private func picture(_ path: String, _ canvas: CGRect, blur: CGFloat) -> CIImage? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let q: CGFloat = blur > 0.02 ? 0.25 : 1
        let size = CGSize(width: canvas.width * q, height: canvas.height * q)
        var loaded = true
        let image = sprite("picture \(path)", size) { ctx, s in
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 4096,
                  ] as CFDictionary) else { loaded = false; return }
            let k = max(s.width / CGFloat(cg.width), s.height / CGFloat(cg.height))
            let w = CGFloat(cg.width) * k, h = CGFloat(cg.height) * k
            ctx.translateBy(x: 0, y: s.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: CGRect(x: (s.width - w) / 2, y: (s.height - h) / 2, width: w, height: h))
        }
        return loaded ? lay(image, over: canvas) : nil
    }

    private func background(_ style: VideoStyle, _ canvas: CGRect, time: Double) -> CIImage {
        let blur = CGFloat(style.backgroundBlur)
        var image: CIImage?
        switch style.background {
        case .none: return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: canvas)
        case .color: return CIImage(color: style.color.ci()).cropped(to: canvas)
        case .gradient:
            let a = style.gradientAngle * .pi / 180
            let dx = CGFloat(sin(a)), dy = CGFloat(cos(a))
            let half = (abs(dx) * canvas.width + abs(dy) * canvas.height) / 2
            return CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: canvas.midX - dx * half, y: canvas.midY - dy * half),
                "inputPoint1": CIVector(x: canvas.midX + dx * half, y: canvas.midY + dy * half),
                "inputColor0": style.gradientA.ci(), "inputColor1": style.gradientB.ci(),
            ])?.outputImage?.cropped(to: canvas) ?? CIImage(color: style.gradientA.ci()).cropped(to: canvas)
        case .animated: return blobs(Self.wallpapers[style.animated % Self.wallpapers.count], canvas, time: time)
        case .wallpaper: return blobs(Self.wallpapers[style.wallpaper % Self.wallpapers.count], canvas, time: nil)
        case .image: image = style.imagePath.flatMap { picture($0, canvas, blur: blur) }
        case .desktop: image = style.desktopPath.flatMap { picture($0, canvas, blur: blur) }
        }
        guard let found = image else { return blobs(Self.wallpapers[0], canvas, time: nil) }
        guard blur > 0.02 else { return found.cropped(to: canvas) }
        return found.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blur * 0.04 * canvas.height])
            .cropped(to: canvas)
    }

    // MARK: Text

    private func textSprite(_ text: String, font: NSFont, color: NSColor, box: Bool, maxWidth: CGFloat) -> CIImage {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if !box {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.7)
            s.shadowBlurRadius = font.pointSize * 0.25
            attributes[.shadow] = s
        }
        let string = NSAttributedString(string: text, attributes: attributes)
        let bounds = string.boundingRect(with: CGSize(width: maxWidth, height: 10_000),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
        let px = font.pointSize * 0.7, py = font.pointSize * 0.4
        let size = CGSize(width: ceil(bounds.width) + px * 2, height: ceil(bounds.height) + py * 2)
        let c = RGB(color)
        return sprite("text \(text) \(font.pointSize) \(c.r) \(c.g) \(c.b) \(box)", size) { ctx, s in
            if box {
                ctx.setFillColor(CGColor(srgbRed: 0.067, green: 0.094, blue: 0.153, alpha: 0.86))
                ctx.addPath(Self.path(CGRect(origin: .zero, size: s), font.pointSize * 0.45, smooth: true))
                ctx.fillPath()
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            string.draw(with: CGRect(x: px, y: py, width: s.width - px * 2, height: s.height - py * 2),
                        options: [.usesLineFragmentOrigin, .usesFontLeading])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    // MARK: Shapes (inside the recorded image, so they follow the zoom)

    private func shape(_ shape: ShapeSegment, on image: CIImage, content: CGRect, base: CGRect, H: CGFloat, alpha: CGFloat) -> CIImage {
        let r = shape.rect
        let k = content.width / max(base.width, 1)
        let zone = CGRect(x: content.minX + r.minX * content.width, y: content.minY + r.minY * content.height,
                          width: r.width * content.width, height: r.height * content.height)
        if shape.kind == .blur {
            let box = flip(zone, H).integral
            guard box.width > 2, box.height > 2 else { return image }
            // Big blocks then blur, never faded: what is hidden stays hidden from the first frame
            let block = max(8, content.width * 0.018)
            let hidden = image.cropped(to: box).clampedToExtent()
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block,
                                                            kCIInputCenterKey: CIVector(x: box.midX, y: box.midY)])
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: block * 0.6])
                .cropped(to: box)
            return hidden.composited(over: image)
        }
        let line = max(1.5, CGFloat(0.002 + shape.thickness * 0.012) * base.width)
        let pad = line * 4
        let small = CGSize(width: r.width * base.width + pad * 2, height: r.height * base.height + pad * 2)
        let left = shape.x1 <= shape.x2, top = shape.y1 <= shape.y2
        let color = shape.color
        let key = "shape \(shape.kind) \(shape.filled) \(Int(line * 4)) \(color.r) \(color.g) \(color.b) \(left) \(top) \(shape.text)"
        let picture = sprite(key, small) { ctx, s in
            let box = CGRect(x: pad, y: pad, width: s.width - pad * 2, height: s.height - pad * 2)
            ctx.setStrokeColor(color.cg())
            ctx.setLineWidth(line)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            switch shape.kind {
            case .rectangle, .ellipse:
                let path = shape.kind == .ellipse ? CGPath(ellipseIn: box, transform: nil) : Self.path(box, line * 2, smooth: true)
                ctx.addPath(path)
                if shape.filled { ctx.setFillColor(color.cg(0.28)); ctx.drawPath(using: .fillStroke) } else { ctx.strokePath() }
            case .arrow:
                let from = CGPoint(x: left ? box.minX : box.maxX, y: top ? box.minY : box.maxY)
                let to = CGPoint(x: left ? box.maxX : box.minX, y: top ? box.maxY : box.minY)
                let a = atan2(to.y - from.y, to.x - from.x), head = line * 3.6
                ctx.move(to: from)
                ctx.addLine(to: to)
                for d in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
                    ctx.move(to: to)
                    ctx.addLine(to: CGPoint(x: to.x + cos(a + d) * head, y: to.y + sin(a + d) * head))
                }
                ctx.strokePath()
            case .text:
                // The biggest size that fits in the box
                var size = max(8, box.height * 0.8)
                func make(_ size: CGFloat) -> NSAttributedString {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    return NSAttributedString(string: shape.text, attributes: [
                        .font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color.nsColor, .paragraphStyle: paragraph,
                    ])
                }
                while size > 8 {
                    let b = make(size).boundingRect(with: CGSize(width: box.width, height: 10_000), options: [.usesLineFragmentOrigin])
                    if b.height <= box.height && b.width <= box.width { break }
                    size *= 0.92
                }
                let string = make(size)
                let b = string.boundingRect(with: CGSize(width: box.width, height: 10_000), options: [.usesLineFragmentOrigin])
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                string.draw(with: CGRect(x: box.minX, y: box.midY - b.height / 2, width: box.width, height: b.height + 2),
                            options: [.usesLineFragmentOrigin])
                NSGraphicsContext.restoreGraphicsState()
            case .blur: break
            }
        }
        let placed = lay(picture, over: flip(zone.insetBy(dx: -pad * k, dy: -pad * k), H))
        return faded(placed, alpha).composited(over: image)
    }

    // MARK: Frame

    func render(_ scene: RenderScene, screen: CIImage, camera: CIImage?, time t: Double, size: CGSize) -> CIImage {
        let canvas = CGRect(origin: .zero, size: size), H = size.height
        let style = scene.edit.style
        let s = scene.state(at: t, canvas: size)
        let covered = s.cardOpacity > 0.999 && s.corner < 0.5 && s.zoomed.insetBy(dx: -1, dy: -1).contains(canvas)
        var out = covered ? CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: canvas) : background(style, canvas, time: t)
        let onBackground = style.background != .none

        if s.cardOpacity > 0.001 {
            let k = s.scale
            let card = flip(s.zoomed, H)
            let content = s.content
            let W0 = screen.extent.width, H0 = screen.extent.height
            let crop = scene.edit.crop
            let part = CGRect(x: screen.extent.minX + crop.x * W0, y: screen.extent.minY + (1 - crop.y - crop.h) * H0,
                              width: crop.w * W0, height: crop.h * H0)
            var image = fill(screen, part: part, rect: flip(content, H))
            let base = CGRect(x: 0, y: 0, width: content.width / max(k, 0.01), height: content.height / max(k, 0.01))

            for item in scene.edit.shapes where t >= item.start && t <= item.end {
                let alpha = min(1, (t - item.start) / 0.15, (item.end - t) / 0.15)
                image = shape(item, on: image, content: content, base: base, H: H, alpha: CGFloat(max(0, alpha)))
            }

            if let input = scene.input, style.cursorHalo || style.clickRipple {
                func place(_ p: CGPoint) -> CGPoint {
                    let q = scene.cropped(p)
                    return CGPoint(x: content.minX + q.x * content.width, y: content.minY + q.y * content.height)
                }
                let unit = content.width * 0.03
                if style.cursorHalo, let p = input.position(at: t) {
                    let c = place(p)
                    let halo = sprite("halo \(style.cursorColor)", CGSize(width: 128, height: 128)) { ctx, s in
                        ctx.setFillColor(style.cursorColor.cg(0.35))
                        ctx.fillEllipse(in: CGRect(origin: .zero, size: s))
                    }
                    image = lay(halo, over: flip(CGRect(x: c.x - unit, y: c.y - unit, width: unit * 2, height: unit * 2), H)).composited(over: image)
                }
                if style.clickRipple {
                    for click in input.clicks where t >= click.t && t < click.t + 0.5 {
                        let f = CGFloat((t - click.t) / 0.5), r = unit * (0.35 + 1.1 * f)
                        let c = place(CGPoint(x: click.x, y: click.y))
                        let ring = sprite("ripple \(style.cursorColor)", CGSize(width: 160, height: 160)) { ctx, s in
                            ctx.setFillColor(style.cursorColor.cg(0.25))
                            ctx.setStrokeColor(style.cursorColor.cg())
                            ctx.setLineWidth(10)
                            ctx.addEllipse(in: CGRect(origin: .zero, size: s).insetBy(dx: 6, dy: 6))
                            ctx.drawPath(using: .fillStroke)
                        }
                        image = faded(lay(ring, over: flip(CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), H)), 1 - f)
                            .composited(over: image)
                    }
                }
                image = image.cropped(to: flip(content, H))
            }

            if s.bar * k > 1 {
                let strip = CGRect(x: s.zoomed.minX, y: s.zoomed.minY, width: s.zoomed.width, height: s.bar * k + 1)
                let browser = style.frame == .browser
                let bar = sprite("bar \(browser)", CGSize(width: strip.width / k, height: strip.height / k)) { ctx, z in
                    ctx.setFillColor(CGColor(srgbRed: 0.106, green: 0.141, blue: 0.224, alpha: 1))
                    ctx.fill(CGRect(origin: .zero, size: z))
                    let d = z.height * (browser ? 0.28 : 0.36)
                    for (i, hex) in [UInt32(0xFF5F57), 0xFEBC2E, 0x28C840].enumerated() {
                        ctx.setFillColor(RGB(hex: hex).cg())
                        ctx.fillEllipse(in: CGRect(x: z.height * 0.55 + CGFloat(i) * d * 1.65, y: (z.height - d) / 2, width: d, height: d))
                    }
                    if browser {
                        ctx.setFillColor(CGColor(srgbRed: 0.067, green: 0.094, blue: 0.153, alpha: 1))
                        let field = CGRect(x: z.width * 0.27, y: z.height * 0.2, width: z.width * 0.46, height: z.height * 0.6)
                        ctx.addPath(Self.path(field, field.height * 0.35, smooth: true))
                        ctx.fillPath()
                    }
                }
                image = lay(bar, over: flip(strip, H)).composited(over: image)
            }

            if style.notch, s.bar < 1 {
                let w = s.zoomed.width * 0.12, h = w * 0.17
                let notch = sprite("notch", CGSize(width: w / k, height: h / k)) { ctx, z in
                    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                    ctx.addPath(Self.path(CGRect(x: 0, y: -z.height, width: z.width, height: z.height * 2), z.height * 0.35, smooth: true))
                    ctx.fillPath()
                }
                image = lay(notch, over: flip(CGRect(x: s.zoomed.midX - w / 2, y: s.zoomed.minY, width: w, height: h), H)).composited(over: image)
            }

            let baseSize = CGSize(width: s.zoomed.width / k, height: s.zoomed.height / k)
            if s.corner >= 0.5 {
                image = masked(image, lay(maskSprite(baseSize, s.corner, smooth: style.squircle), over: card))
            }
            if style.border {
                let line = max(1, CGFloat(style.borderWidth) * 0.012 * s.card.width)
                let border = sprite("border \(Int(line * 4)) \(Int(s.corner * 4)) \(style.squircle) \(style.borderColor)", baseSize) { ctx, z in
                    ctx.setStrokeColor(style.borderColor.cg())
                    ctx.setLineWidth(line)
                    ctx.addPath(Self.path(CGRect(origin: .zero, size: z).insetBy(dx: line / 2, dy: line / 2), max(0, s.corner - line / 2), smooth: style.squircle))
                    ctx.strokePath()
                }
                image = lay(border, over: card).composited(over: image)
            }
            if style.motionBlur > 0.01, s.zoomSpeed > 0.002 {
                image = image.applyingFilter("CIZoomBlur", parameters: [
                    kCIInputCenterKey: CIVector(x: canvas.midX, y: canvas.midY),
                    kCIInputAmountKey: min(24, s.zoomSpeed * CGFloat(style.motionBlur) * 260),
                ])
            }
            if onBackground, style.shadow > 0.01, !covered {
                out = faded(shadow(of: card, corner: s.corner * k, smooth: style.squircle, strength: CGFloat(style.shadow)), s.cardOpacity)
                    .composited(over: out)
            }
            out = faded(image, s.cardOpacity).composited(over: out)
        }

        if let camera, s.cameraOpacity > 0.001, s.camera.width > 2, s.camera.height > 2 {
            let box = flip(s.camera, H)
            let smooth = style.cameraShape != .circle || s.bubble < 0.5
            var image = fill(camera, part: camera.extent, rect: box, mirrored: style.cameraMirror)
            if s.cameraCorner >= 0.5 {
                image = masked(image, lay(maskSprite(s.camera.size, s.cameraCorner, smooth: smooth), over: box))
            }
            if style.cameraRing, s.bubble > 0.01 {
                let line = max(2, min(box.width, box.height) * 0.018)
                let ring = sprite("ring \(Int(s.cameraCorner * 4)) \(smooth)", s.camera.size) { ctx, z in
                    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.92))
                    ctx.setLineWidth(line)
                    ctx.addPath(Self.path(CGRect(origin: .zero, size: z).insetBy(dx: line / 2, dy: line / 2), s.cameraCorner - line / 2, smooth: smooth))
                    ctx.strokePath()
                }
                image = faded(lay(ring, over: box), s.bubble).composited(over: image)
            }
            if style.cameraShadow > 0.01, !box.insetBy(dx: -1, dy: -1).contains(canvas), s.cameraCorner > 0.5 {
                out = faded(shadow(of: box, corner: s.cameraCorner, smooth: smooth, strength: CGFloat(style.cameraShadow)), s.cameraOpacity)
                    .composited(over: out)
            }
            out = faded(image, s.cameraOpacity).composited(over: out)
        }

        // Shortcuts and captions stay in place, over everything
        let short = min(size.width, size.height)
        var bottom = short * 0.06
        if style.showCaptions, let caption = scene.edit.captions.first(where: { t >= $0.start && t < $0.end }), !caption.text.isEmpty {
            let font = NSFont.systemFont(ofSize: max(8, short * CGFloat(0.022 + style.captionSize * 0.045)), weight: .semibold)
            let label = textSprite(caption.text, font: font, color: style.captionColor.nsColor, box: style.captionBox, maxWidth: size.width * 0.8)
            let z = label.extent.size
            let y = style.captionTop ? short * 0.06 : size.height - short * 0.06 - z.height
            out = lay(label, over: flip(CGRect(x: (size.width - z.width) / 2, y: y, width: z.width, height: z.height), H)).composited(over: out)
            if !style.captionTop { bottom += z.height + short * 0.02 }
        }
        if style.showKeys, let key = scene.input?.keys.last(where: { t >= $0.t && t < $0.t + 1.3 }) {
            let font = NSFont.systemFont(ofSize: max(8, short * CGFloat(0.025 + style.keysSize * 0.05)), weight: .semibold)
            let label = textSprite(key.label, font: font, color: .white, box: true, maxWidth: size.width * 0.5)
            let z = label.extent.size
            let alpha = CGFloat(min(1, (t - key.t) / 0.08, (key.t + 1.3 - t) / 0.25))
            out = faded(lay(label, over: flip(CGRect(x: (size.width - z.width) / 2, y: size.height - bottom - z.height,
                                                     width: z.width, height: z.height), H)), alpha).composited(over: out)
        }
        return out.cropped(to: canvas)
    }
}
