// swift tools/make_icon.swift macos/App/Assets.xcassets/AppIcon.appiconset
import AppKit
let dir = URL(fileURLWithPath: CommandLine.arguments[1]); var images: [[String: String]] = []
func draw(_ n: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(n) / 1024, y: CGFloat(n) / 1024)
    func rgb(_ h: Int) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
    c.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [rgb(0x0E3B43), rgb(0x06181D)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    let eye = CGMutablePath(); eye.move(to: CGPoint(x: 190, y: 530)) // almond
    eye.addCurve(to: CGPoint(x: 834, y: 530), control1: CGPoint(x: 350, y: 800), control2: CGPoint(x: 674, y: 800))
    eye.addCurve(to: CGPoint(x: 190, y: 530), control1: CGPoint(x: 674, y: 260), control2: CGPoint(x: 350, y: 260))
    c.addPath(eye); c.setFillColor(rgb(0xF4FBFA)); c.fillPath()
    c.setFillColor(rgb(0x2ED4BF)); c.fillEllipse(in: CGRect(x: 377, y: 395, width: 270, height: 270))
    // The pupil is a cursor arrow.
    let a = CGMutablePath(), p = [(0, 0), (0, -190), (44, -148), (76, -222), (112, -206), (81, -134), (140, -134)].map { CGPoint(x: 462 + $0.0, y: 638 + $0.1) }
    a.addLines(between: p); a.closeSubpath(); c.addPath(a); c.setFillColor(rgb(0x06181D)); c.setStrokeColor(rgb(0x06181D)); c.setLineWidth(14); c.setLineJoin(.round); c.drawPath(using: .fillStroke)
    return r.representation(using: .png, properties: [:])!
}
for s in [16, 32, 128, 256, 512] { for k in [1, 2] {
    let f = "icon_\(s)@\(k)x.png"; try! draw(s * k).write(to: dir.appendingPathComponent(f)); images.append(["idiom": "mac", "size": "\(s)x\(s)", "scale": "\(k)x", "filename": f])
} }
try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]] as [String: Any], options: .prettyPrinted).write(to: dir.appendingPathComponent("Contents.json"))
