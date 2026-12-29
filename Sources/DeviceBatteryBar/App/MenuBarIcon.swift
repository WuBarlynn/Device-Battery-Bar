import AppKit
import SwiftUI
import DeviceBatteryCore

/// Renders the overlapping gap-ring status icon as a colored (non-template) NSImage.
/// Inner ring = mouse (Logitech), outer ring = keyboard (NuPhy).
/// Each ring has a gray base "track" underneath, with a colored arc on top that
/// starts at 12 o'clock and fills clockwise by battery level — so the unfilled
/// gap shows the gray track.
extension NSImage {
    static func batteryBar(mouse: DeviceState, keyboard: DeviceState) -> NSImage {
        let size = NSSize(width: 20, height: 20)
        let image = NSImage(size: size, flipped: false) { _ in
            let center = NSPoint(x: 10, y: 10)
            // Outer ring = keyboard, inner ring = mouse. Thick strokes, no gap
            // between the two rings (they overlap slightly).
            drawRing(center: center, radius: 8.0, lineWidth: 3.0, state: keyboard)
            drawRing(center: center, radius: 5.5, lineWidth: 3.0, state: mouse)
            if keyboard.isUnknown || mouse.isUnknown {
                drawQuestionMark(center: center)
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Subtle gray used for the base track (and the "unknown" empty ring).
    private static let trackColor = NSColor.systemGray.withAlphaComponent(0.5)

    private static func drawRing(center: NSPoint, radius: CGFloat, lineWidth: CGFloat, state: DeviceState) {
        // 1. Gray track (full circle) — always drawn, visible through the gap.
        let track = NSBezierPath()
        track.lineWidth = lineWidth
        track.lineCapStyle = .butt
        trackColor.setStroke()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
        track.stroke()

        // 2. Colored arc on top (only when battery level is known).
        guard let percent = state.percent else { return }

        let clamped = Double(min(max(percent, 0), 100))
        let filled = 360.0 * clamped / 100.0

        let arc = NSBezierPath()
        arc.lineWidth = lineWidth
        ringColor(for: state).setStroke()

        if filled >= 359.5 {
            arc.lineCapStyle = .butt
            arc.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360, clockwise: false)
        } else {
            // Start at 12 o'clock, sweep clockwise; the gap ends up at the top-left.
            // Butt caps keep the gap a clean, visible notch. Round caps extend half
            // the stroke width past each end, which visually closes small gaps near
            // 100% (e.g. 95% would look like a full ring).
            arc.lineCapStyle = .butt
            arc.appendArc(withCenter: center,
                          radius: radius,
                          startAngle: 90.0,
                          endAngle: 90.0 - CGFloat(filled),
                          clockwise: true)
        }
        arc.stroke()
    }

    private static func ringColor(for state: DeviceState) -> NSColor {
        switch state.ringColor {
        case .blue: return .systemBlue
        case .green: return .systemGreen
        case .yellow: return .systemYellow
        case .red: return .systemRed
        case .gray: return trackColor
        }
    }

    private static func drawQuestionMark(center: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .bold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let str = NSAttributedString(string: "?", attributes: attrs)
        let s = str.size()
        str.draw(at: NSPoint(x: center.x - s.width / 2, y: center.y - s.height / 2))
    }
}

struct MenuBarIcon: View {
    let snapshot: BatterySnapshot

    var body: some View {
        Image(nsImage: .batteryBar(mouse: snapshot.mouse, keyboard: snapshot.keyboard))
            .frame(width: 20, height: 20, alignment: .center)
    }
}
