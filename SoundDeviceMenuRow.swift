import AppKit
import Combine

final class SoundDeviceMenuRow: NSButton {
    private let performPrimaryAction: (() -> Void)?
    private let performDisconnect: (() -> Void)?
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private var hovered = false
    private var busy = false
    var operationObservation: AnyCancellable?

    init(item: NSMenuItem, connected: Bool, battery: Int?, trailingSymbol: String?, action: (() -> Void)?, disconnect: (() -> Void)?) {
        performPrimaryAction = action
        performDisconnect = disconnect
        super.init(frame: NSRect(x: 0, y: 0, width: 286, height: 28))
        autoresizingMask = [.width]
        isBordered = false
        focusRingType = .none
        target = self
        self.action = #selector(activate)
        setAccessibilityLabel(item.title)
        if action == nil {
            isEnabled = false
            setAccessibilityRole(.staticText)
            setAccessibilityValue(item.accessibilityValue())
        }

        let badge = NSView()
        badge.widthAnchor.constraint(equalToConstant: 22).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 22).isActive = true
        icon.image = item.image
        icon.frame = NSRect(x: 0, y: 0, width: 22, height: 22)
        badge.addSubview(icon)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.frame = NSRect(x: 3, y: 3, width: 16, height: 16)
        spinner.isDisplayedWhenStopped = false
        badge.addSubview(spinner)

        let name = NSTextField(labelWithString: item.title)
        name.font = .menuFont(ofSize: 0)
        name.textColor = connected ? .labelColor : .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let contents = NSStackView(views: [badge, name])
        contents.distribution = .fill
        contents.alignment = .centerY
        contents.spacing = 8
        if let battery {
            let percent = NSTextField(labelWithString: Double(battery).formatted(.percent.scale(1)))
            percent.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            percent.textColor = .secondaryLabelColor
            let batteryIcon = NSImageView()
            batteryIcon.image = Self.batteryImage(level: battery)
            let reading = NSStackView(views: [percent, batteryIcon])
            reading.alignment = .centerY
            reading.spacing = 4
            reading.setHuggingPriority(.required, for: .horizontal)
            contents.addArrangedSubview(reading)
            setAccessibilityValue(percent.stringValue)
        } else {
            if let trailingSymbol, let image = NSImage(systemSymbolName: trailingSymbol, accessibilityDescription: nil) {
                let accessory = NSImageView(image: image)
                accessory.contentTintColor = .secondaryLabelColor
                accessory.setContentHuggingPriority(.required, for: .horizontal)
                contents.addArrangedSubview(accessory)
            }
            if !connected { setAccessibilityValue(localized("未接続")) }
        }
        addSubview(contents)
        contents.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contents.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            contents.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            contents.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func batteryImage(level: Int) -> NSImage {
        NSImage(size: NSSize(width: 20, height: 10), flipped: false) { bounds in
            let body = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width - 2, height: bounds.height)
            let terminal = NSRect(x: body.maxX + 1, y: body.midY - 1.5, width: 1, height: 3)
            let outline = NSBezierPath(roundedRect: body, xRadius: 2.5, yRadius: 2.5)
            NSColor.secondaryLabelColor.withAlphaComponent(0.25).setFill()
            outline.fill()
            NSBezierPath(roundedRect: terminal, xRadius: 0.5, yRadius: 0.5).fill()

            NSGraphicsContext.saveGraphicsState()
            outline.addClip()
            NSColor.secondaryLabelColor.setFill()
            NSBezierPath.fill(NSRect(x: body.minX, y: body.minY,
                                     width: body.width * CGFloat(level) / 100, height: body.height))
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled, hovered || enclosingMenuItem?.isHighlighted == true else { return }
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0), xRadius: 7, yRadius: 7).fill()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false }
        updateSpinner()
    }

    func updateOperation(busy: Bool, enabled: Bool) {
        self.busy = busy
        isEnabled = enabled
        updateSpinner()
    }

    private func updateSpinner() {
        icon.isHidden = busy
        spinner.isHidden = !busy
        if busy && window != nil { spinner.startAnimation(nil) }
        else { spinner.stopAnimation(nil) }
    }

    @objc func activate() {
        if isEnabled { performPrimaryAction?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, performDisconnect != nil else { return }
        let context = NSMenu()
        context.command(localized("切断"), target: self, action: #selector(disconnect))
        NSMenu.popUpContextMenu(context, with: event, for: self)
    }

    @objc private func disconnect() { performDisconnect?() }
}
