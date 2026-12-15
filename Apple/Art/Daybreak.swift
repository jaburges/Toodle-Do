// Regenerate on macOS from the repository root: xcrun swift Apple/Art/Daybreak.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)

private func color(_ hex: Int, alpha: CGFloat = 1) -> CGColor {
    let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: sRGB, components: channels + [alpha])!
}

private func gradient(_ colors: CGColor...) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!
}

// Top-left origin. The inner slopes of the two ridges repeat the check's angle.
private func landscape(_ c: CGContext, small: Bool) {
    func wash(_ path: CGPath, _ start: CGPoint, _ end: CGPoint, _ paint: CGGradient) {
        c.saveGState()
        c.addPath(path)
        c.clip()
        c.drawLinearGradient(paint, start: start, end: end,
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }

    wash(CGPath(rect: canvas, transform: nil), .zero, CGPoint(x: 0, y: 510),
         gradient(color(0x94e4d7), color(0xe6f7df), color(0xffedcd)))
    let sunrise = CGPoint(x: 443, y: 323)
    c.drawRadialGradient(gradient(color(0xffe797), color(0xfff7d3, alpha: 0.85),
                                  color(0xfff7d3, alpha: 0)),
                         startCenter: sunrise, startRadius: 0,
                         endCenter: sunrise, endRadius: 426, options: [])
    let radius: CGFloat = small ? 216 : 197
    let sun = CGRect(x: sunrise.x - radius, y: sunrise.y - radius,
                     width: 2 * radius, height: 2 * radius)
    wash(CGPath(ellipseIn: sun, transform: nil), CGPoint(x: 420, y: sun.minY),
         CGPoint(x: 458, y: sun.maxY),
         gradient(color(0xffdb55), color(0xffa635), color(0xff6939)))

    // Each ridge runs off both sides of the artboard for full-bleed iOS artwork.
    func ridge(_ draw: (CGMutablePath) -> Void) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 1024))
        draw(path)
        path.addLine(to: CGPoint(x: 1024, y: 1024))
        path.closeSubpath()
        return path
    }

    let west = ridge { p in
        p.addLine(to: CGPoint(x: 0, y: 411))
        p.addLine(to: CGPoint(x: 131, y: 297))
        p.addQuadCurve(to: CGPoint(x: 224, y: 299), control: CGPoint(x: 178, y: 257))
        p.addLine(to: CGPoint(x: 1024, y: 1024))
    }
    wash(west, CGPoint(x: 292, y: 265), CGPoint(x: 92, y: 645),
         gradient(color(0x50ceb2), color(0x02897d)))

    let east = ridge { p in
        p.addLine(to: CGPoint(x: 0, y: 848))
        p.addLine(to: CGPoint(x: 752, y: 221))
        p.addQuadCurve(to: CGPoint(x: 855, y: 222), control: CGPoint(x: 804, y: 178))
        p.addLine(to: CGPoint(x: 1024, y: 368))
    }
    wash(east, CGPoint(x: 600, y: 222), CGPoint(x: 891, y: 731),
         gradient(color(0x17b39e), color(0x007d74), color(0x005951)))

    let foothill = ridge { p in
        p.addLine(to: CGPoint(x: 0, y: 431))
        p.addCurve(to: CGPoint(x: 1024, y: 985), control1: CGPoint(x: 368, y: 443),
                   control2: CGPoint(x: 459, y: 942))
    }
    wash(foothill, CGPoint(x: 233, y: 460), CGPoint(x: 146, y: 947),
         gradient(color(0x008e7f), color(0x006355)))

    let shore = ridge { p in
        p.addLine(to: CGPoint(x: 0, y: 963))
        p.addCurve(to: CGPoint(x: 1024, y: 542), control1: CGPoint(x: 526, y: 944),
                   control2: CGPoint(x: 660, y: 602))
    }
    wash(shore, CGPoint(x: 813, y: 589), CGPoint(x: 618, y: 1024),
         gradient(color(0x00665d), color(0x003d3e)))

    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.setLineWidth(small ? 144 : 124)
    c.setStrokeColor(color(0xffffff))
    c.move(to: CGPoint(x: 237, y: 550))
    c.addLine(to: CGPoint(x: 419, y: 732))
    c.addLine(to: CGPoint(x: 786, y: 365))
    c.strokePath()
}

// Four matching continuous corners, with a transparent margin for the Dock.
private func tile() -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 0, y: -512))
    for i in 0..<4 {
        let rotation = CGAffineTransform(rotationAngle: CGFloat(i) * .pi / 2)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x, y: y).applying(rotation)
        }
        p.addLine(to: point(202, -512))
        p.addCurve(to: point(452, -452), control1: point(366, -512), control2: point(406, -498))
        p.addCurve(to: point(512, -202), control1: point(498, -406), control2: point(512, -366))
    }
    p.closeSubpath()
    var center = CGAffineTransform(translationX: 512, y: 512)
    return p.copy(using: &center)!
}

private func render(pixels: Int, mac: Bool) -> CGImage {
    func bitmap(_ size: Int) -> CGContext {
        let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
        return CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                         bytesPerRow: 0, space: sRGB, bitmapInfo: alpha.rawValue)!
    }
    let size = max(512, pixels * 2)
    let c = bitmap(size)
    let scale = CGFloat(size) / 1024
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: scale, y: -scale)
    landscape(c, small: pixels <= 32)
    if mac && pixels >= 64 {
        c.addPath(tile())
        c.setStrokeColor(color(0xffffff, alpha: 0.32))
        c.setLineWidth(5)
        c.strokePath()
    }
    let output = bitmap(pixels)
    // Clip at the destination so the resampling filter cannot bleed into the margin.
    let inset: CGFloat = mac ? (pixels <= 32 ? 64 : 100) : 0
    let unit = CGFloat(pixels) / 1024
    let zoom = unit * (1024 - 2 * inset) / 1024
    output.translateBy(x: inset * unit, y: inset * unit)
    output.scaleBy(x: zoom, y: zoom)
    if mac {
        output.addPath(tile())
        output.clip()
    }
    output.interpolationQuality = .high
    output.draw(c.makeImage()!, in: canvas)
    return output.makeImage()!
}

private let icons = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)

private func save(_ name: String, pixels: Int, mac: Bool) {
    let url = icons.appendingPathComponent(name)
    let image = render(pixels: pixels, mac: mac)
    guard let png = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fatalError("Cannot open \(url.path)") }
    CGImageDestinationAddImage(png, image, nil)
    precondition(CGImageDestinationFinalize(png), "Cannot write \(url.path)")
}

let ios = "Daybreak-iOS.png"
save(ios, pixels: 1024, mac: false)
var images = [["filename": ios, "idiom": "universal", "platform": "ios", "size": "1024x1024"]]
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let file = "Daybreak-Mac-\(size)@\(scale)x.png"
        save(file, pixels: size * scale, mac: true)
        images.append(["filename": file, "idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
var json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
json.append(0x0a)
try json.write(to: icons.appendingPathComponent("Contents.json"), options: .atomic)
