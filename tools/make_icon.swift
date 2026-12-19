// Genera l'icona dell'app (AppIcon.appiconset) disegnandola con AppKit.
// Uso: swift tools/make_icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(srgbRed: 0.23, green: 0.30, blue: 0.82, alpha: 1),
                        NSColor(srgbRed: 0.47, green: 0.25, blue: 0.75, alpha: 1)])!.draw(in: path, angle: -60)
    // anello di avanzamento
    let c = NSPoint(x: s / 2, y: s / 2)
    let r = rect.width * 0.33
    let track = NSBezierPath()
    track.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 360)
    track.lineWidth = rect.width * 0.075
    NSColor.white.withAlphaComponent(0.22).setStroke()
    track.stroke()
    let arc = NSBezierPath()
    arc.appendArc(withCenter: c, radius: r, startAngle: 90, endAngle: 90 - 270, clockwise: true)
    arc.lineWidth = rect.width * 0.075
    arc.lineCapStyle = .round
    NSColor(srgbRed: 1.0, green: 0.78, blue: 0.30, alpha: 1).setStroke()
    arc.stroke()
    // tocco: berretto di laurea
    let cfg = NSImage.SymbolConfiguration(pointSize: rect.width * 0.3, weight: .semibold)
    if let sym = NSImage(systemSymbolName: "graduationcap.fill", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let tinted = NSImage(size: sym.size, flipped: false) { b in
            sym.draw(in: b)
            NSColor.white.set()
            b.fill(using: .sourceAtop)
            return true
        }
        let w = tinted.size.width, h = tinted.size.height
        tinted.draw(in: NSRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! render(size * scale).write(to: URL(fileURLWithPath: out + "/" + name))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
}
let json: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted]).write(to: URL(fileURLWithPath: out + "/Contents.json"))
let root = (out as NSString).deletingLastPathComponent + "/Contents.json"
try! #"{ "info" : { "author" : "xcode", "version" : 1 } }"#.write(toFile: root, atomically: true, encoding: .utf8)
print("icona generata in", out)
