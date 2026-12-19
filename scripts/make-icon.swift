// 產生 App 圖示：
//   mkdir -p build && swiftc scripts/make-icon.swift -o build/make-icon
//   build/make-icon build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
//   build/make-icon --ios iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import AppKit

let background = NSColor(srgbRed: 0x16 / 255, green: 0x18 / 255, blue: 0x1A / 255, alpha: 1)
let line = NSColor(srgbRed: 0xF3 / 255, green: 0xF1 / 255, blue: 0xEA / 255, alpha: 1)
let gridDot = NSColor(srgbRed: 0x6E / 255, green: 0x72 / 255, blue: 0x76 / 255, alpha: 1)
let today = NSColor(srgbRed: 0xAE / 255, green: 0xF2 / 255, blue: 0xDA / 255, alpha: 1)

// 以下座標都以圓角方形為 100×100，原點在左上角

/// 走勢線：從左邊緣進來，停在「今天」
let start = NSPoint(x: -3, y: 74)
let curves: [(c1: NSPoint, c2: NSPoint, end: NSPoint)] = [
    (NSPoint(x: 16, y: 74), NSPoint(x: 22, y: 56), NSPoint(x: 36, y: 56)),
    (NSPoint(x: 47, y: 56), NSPoint(x: 48, y: 67), NSPoint(x: 58, y: 65)),
    (NSPoint(x: 70, y: 62.5), NSPoint(x: 70, y: 34), NSPoint(x: 83, y: 28)),
]

func distance(_ a: NSPoint, _ b: NSPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

/// 線上的取樣點，用來拿掉會被線壓到的背景點
let samples: [NSPoint] = {
    var points: [NSPoint] = [], from = start
    for c in curves {
        for i in 0...100 {
            let t = CGFloat(i) / 100, u = 1 - t
            let w = [u * u * u, 3 * t * u * u, 3 * t * t * u, t * t * t]
            points.append(NSPoint(x: w[0] * from.x + w[1] * c.c1.x + w[2] * c.c2.x + w[3] * c.end.x,
                                  y: w[0] * from.y + w[1] * c.c1.y + w[2] * c.c2.y + w[3] * c.end.y))
        }
        from = c.end
    }
    return points
}()

func dot(_ center: NSPoint, radius: CGFloat, _ color: NSColor) {
    color.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                width: radius * 2, height: radius * 2)).fill()
}

/// simplified：小尺寸用，不畫點陣，線和圓點加粗
func draw(simplified: Bool) {
    background.setFill()
    NSRect(x: 0, y: 0, width: 100, height: 100).fill()

    if !simplified {
        for column in 0..<7 {
            for row in 0..<7 {
                let p = NSPoint(x: 17 + CGFloat(column) * 11, y: 17 + CGFloat(row) * 11)
                guard samples.allSatisfy({ distance($0, p) > 4.2 }), distance(p, curves[2].end) > 8 else { continue }
                dot(p, radius: 1.1, gridDot)
            }
        }
    }

    let path = NSBezierPath()
    path.move(to: start)
    for c in curves { path.curve(to: c.end, controlPoint1: c.c1, controlPoint2: c.c2) }
    path.lineWidth = simplified ? 7 : 4
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    line.setStroke()
    path.stroke()

    if simplified {
        dot(NSPoint(x: 81, y: 29), radius: 10, today)
    } else {
        dot(curves[2].end, radius: 5.8, today)
    }
}

func png(pixels: Int, simplified: Bool) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        .retagging(with: .sRGB)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    // macOS 圖示格線：1024 裡置中的 824×824 圓角方形
    let unit = CGFloat(pixels) / 1024
    let transform = NSAffineTransform()
    transform.translateX(by: 100 * unit, yBy: 924 * unit)
    transform.scaleX(by: 8.24 * unit, yBy: -8.24 * unit)
    transform.concat()
    NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 100, height: 100), xRadius: 22.5, yRadius: 22.5).addClip()
    draw(simplified: simplified)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// iPhone：1024×1024 填滿、不透明，圓角由系統裁切
func iosPNG() -> Data {
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.translateBy(x: 0, y: 1024)
    context.scaleBy(x: 10.24, y: -10.24)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    draw(simplified: false)
    NSGraphicsContext.current = nil
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

if CommandLine.arguments[1] == "--ios" {
    try! iosPNG().write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! png(pixels: points * scale, simplified: points <= 32).write(to: folder.appendingPathComponent(name))
    }
}
