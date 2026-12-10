import AppKit
import Combine

final class BluetoothMenuRow: NSButton {
    private let performPrimaryAction: () -> Void
    private let performDisconnect: (() -> Void)?
    private let connectionStatus: NSTextField?
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private var hovered = false
    private var busy = false
    var operationObservation: AnyCancellable?

    init(item: NSMenuItem, subtitle: String?, battery: Int?, action: @escaping () -> Void, disconnect: (() -> Void)?) {
        performPrimaryAction = action
        performDisconnect = disconnect
        connectionStatus = subtitle.map { NSTextField(labelWithString: $0) }
        super.init(frame: NSRect(x: 0, y: 0, width: 286, height: subtitle == nil ? 28 : 37))
        autoresizingMask = [.width]
        isBordered = false
        focusRingType = .none
        target = self
        self.action = #selector(activate)
        setAccessibilityLabel(item.title)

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
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [name])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        if let status = connectionStatus {
            status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            status.textColor = .secondaryLabelColor
            labels.addArrangedSubview(status)
        }

        let contents = NSStackView(views: [badge, labels])
        contents.alignment = .centerY
        contents.spacing = 8
        if let battery {
            let percent = NSTextField(labelWithString: Double(battery).formatted(.percent.scale(1)))
            percent.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            percent.textColor = .secondaryLabelColor
            let level = Int((Double(battery) / 25).rounded()) * 25
            let batteryIcon = NSImageView()
            batteryIcon.image = NSImage(systemSymbolName: "battery.\(level)percent", accessibilityDescription: nil)
            batteryIcon.contentTintColor = .secondaryLabelColor
            let reading = NSStackView(views: [percent, batteryIcon])
            reading.alignment = .centerY
            reading.spacing = 4
            reading.setHuggingPriority(.required, for: .horizontal)
            contents.addArrangedSubview(reading)
            setAccessibilityValue(percent.stringValue)
        } else if let subtitle {
            setAccessibilityValue(subtitle)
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

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered || enclosingMenuItem?.isHighlighted == true else { return }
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
        connectionStatus?.isHidden = busy
        if busy && window != nil { spinner.startAnimation(nil) }
        else { spinner.stopAnimation(nil) }
    }

    @objc func activate() {
        if isEnabled { performPrimaryAction() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isEnabled, performDisconnect != nil else { return }
        let context = NSMenu()
        context.command(localized("切断"), target: self, action: #selector(disconnect))
        NSMenu.popUpContextMenu(context, with: event, for: self)
    }

    @objc private func disconnect() { performDisconnect?() }
}
