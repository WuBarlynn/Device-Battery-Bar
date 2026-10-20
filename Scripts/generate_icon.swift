import AppKit

/// Generates AppIcon.iconset/*.png for the app icon, then run:
///   iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns
/// Icon: deep-blue gradient squircle with two concentric gap-rings
/// (outer = green/keyboard, inner = blue/mouse) over translucent tracks.

let iconsetDir = "AppIcon.iconset"

let sizes: [(name: String, px: CGFloat)] = [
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

try? FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)

func ringColor(_ outer: Bool) -> NSColor {
    outer
        ? NSColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1)   // green (keyboard)
        : NSColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1)    // blue (mouse)
}

func drawRing(center: NSPoint, radius: CGFloat, lineWidth: CGFloat, percent: CGFloat, color: NSColor) {
    let track = NSColor.white.withAlphaComponent(0.22)
    let trackPath = NSBezierPath()
    trackPath.lineWidth = lineWidth
    trackPath.lineCapStyle = .round
    track.setStroke()
    trackPath.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
    trackPath.stroke()

    let filled = 360.0 * percent / 100.0
    let arc = NSBezierPath()
    arc.lineWidth = lineWidth
    arc.lineCapStyle = .round
    color.setStroke()
    if filled >= 359.5 {
        arc.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
    } else {
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - filled, clockwise: true)
    }
    arc.stroke()
}

func renderIcon(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let corner = size * 0.2237
        let bgRect = NSRect(x: 0, y: 0, width: size, height: size)
        let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: corner, yRadius: corner)
        let gradient = NSGradient(colors: [
            NSColor(red: 0.13, green: 0.31, blue: 0.56, alpha: 1),
            NSColor(red: 0.045, green: 0.08, blue: 0.16, alpha: 1)
        ])!
        gradient.draw(in: bgPath, angle: -90)

        let border = NSBezierPath(roundedRect: bgRect.insetBy(dx: 0.5, dy: 0.5), xRadius: corner, yRadius: corner)
        border.lineWidth = 1
        NSColor.white.withAlphaComponent(0.12).setStroke()
        border.stroke()

        let center = NSPoint(x: size / 2, y: size / 2)
        drawRing(center: center, radius: size * 0.36,  lineWidth: size * 0.105, percent: 88, color: ringColor(true))
        drawRing(center: center, radius: size * 0.205, lineWidth: size * 0.105, percent: 62, color: ringColor(false))
        return true
    }
    image.isTemplate = false
    return image
}

func savePNG(_ image: NSImage, to path: String) {
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        print("FAILED to encode \(path)")
        return
    }
    try? png.write(to: URL(fileURLWithPath: path))
    print("wrote \(path) (\(Int(size(of: image))))")
}

func size(of image: NSImage) -> CGFloat { image.size.width }

for s in sizes {
    savePNG(renderIcon(size: s.px), to: "\(iconsetDir)/\(s.name)")
}
print("done — run: iconutil -c icns \(iconsetDir) -o Resources/AppIcon.icns")
