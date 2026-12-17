import Cocoa

// swift tools/make_icon.swift NetFork.iconset app/AppIcon.icns
guard CommandLine.arguments.count >= 2 else { fatalError("Expected an output .iconset directory") }
let outDir = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
        return CGColor(colorSpace: space, components: rgb + [alpha])!
    }
    func gradient(_ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
        let fill = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
        ctx.drawLinearGradient(fill, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 187, cornerHeight: 187, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 24, color: color(0x001438, 0.28))
    ctx.addPath(tile)
    ctx.setFillColor(color(0x174ad8))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.clip()
    gradient([color(0x27baff), color(0x1165ec), color(0x192ba7)],
             CGPoint(x: 265, y: 945), CGPoint(x: 745, y: 80))
    ctx.addPath(tile)
    ctx.setLineWidth(10)
    ctx.setStrokeColor(color(0xffffff, 0.22))
    ctx.strokePath()

    func branch(_ direction: CGFloat, _ colors: [CGColor]) {
        func point(_ dx: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: 512 + direction * dx, y: y)
        }
        let path = CGMutablePath()
        path.move(to: point(0, direction > 0 ? 370 : 280))
        path.addLine(to: point(0, 398))
        path.addCurve(to: point(76, 560), control1: point(0, 465), control2: point(20, 504))
        path.addLine(to: point(232, 716))
        path.move(to: point(87, 716))
        path.addLine(to: point(232, 716))
        path.addLine(to: point(232, 571))
        let outline = path.copy(strokingWithWidth: 100, lineCap: .round, lineJoin: .round, miterLimit: 10)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 22, color: color(0x00184f, 0.28))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(outline)
        ctx.clip()
        gradient(colors, point(0, 330), point(180, 775))
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
    branch(1, [color(0x0084b6), color(0x21e5c7), color(0x99ffe1)])
    branch(-1, [color(0xe2f4ff), color(0xffffff)])
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

// ICNS 数据块以四字节类型和大端长度开头。
func chunk(_ type: String, _ payload: Data) -> Data {
    let length = UInt32(payload.count + 8).bigEndian
    return Data(type.utf8) + withUnsafeBytes(of: length) { Data($0) } + payload
}

let types = ["icp4", "ic11", "icp5", "ic12", "ic07", "ic13", "ic08", "ic14", "ic09", "ic10"]
var contents = Data()
for (type, (name, px)) in zip(types, sizes) {
    guard let data = renderIcon(size: px) else { fatalError("Cannot render \(name)") }
    try data.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    contents.append(chunk(type, data))
}
if CommandLine.arguments.count > 2 {
    try chunk("icns", contents).write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
}
