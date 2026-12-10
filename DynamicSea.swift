import AppKit

// Allow positioning within the top band that AppKit normally reserves.
final class TopPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class ClockView: NSView {
    var dropdown: NSMenu?
    var utc = false
    let formatter = DateFormatter()
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if let dropdown {
            dropdown.popUp(positioning: nil, at: NSPoint(x: bounds.minX, y: bounds.minY - 1), in: self)
            return
        }
        utc.toggle()
        needsDisplay = true
    }
    override func rightMouseDown(with event: NSEvent) { NSApp.terminate(nil) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.04, green: 0.12, blue: 0.15, alpha: 1).setFill()
        bounds.fill()
        let date = Date()
        formatter.timeZone = utc ? TimeZone(secondsFromGMT: 0) : .current
        func drawLine(_ format: String, _ size: CGFloat, _ y: CGFloat, _ color: NSColor) {
            formatter.dateFormat = format
            let label = formatter.string(from: date) as NSString
            label.draw(at: NSPoint(x: 8, y: y), withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium), .foregroundColor: color])
        }
        drawLine("HH:mm:ss", bounds.height * 0.48, bounds.height * 0.36, .white)
        drawLine("MMM d EEE  z", bounds.height * 0.25, 0, .systemMint)
    }
}

