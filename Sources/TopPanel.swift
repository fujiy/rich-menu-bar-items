import AppKit

// Allow positioning within the top band that AppKit normally reserves.
final class TopPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
