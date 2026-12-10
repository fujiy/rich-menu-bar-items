import AppKit
import CoreLocation
import CoreWLAN

final class WiFiControls: NSObject, CLLocationManagerDelegate {
    private let location = CLLocationManager()
    private let queue = DispatchQueue(label: "RichMenuBarItems.wifi", qos: .userInitiated)
    private var networks: [CWNetwork] = []
    private var lastScan: Date?
    private var scanning = false
    private var scanFailed = false
    private var changing = false
    private weak var otherMenu: NSMenu?
    private var shownNames: Set<String> = []

    override init() {
        super.init()
        location.delegate = self
    }

    private var canScan: Bool {
        location.authorizationStatus == .authorizedAlways
    }

    func populate(_ menu: NSMenu) {
        menu.showsStateColumn = false
        if let interface = CWWiFiClient.shared().interface() {
            let on = interface.powerOn()
            addPowerSwitch(to: menu, on: on)
            if on {
                let current = interface.ssid()
                let profiles = canScan ? (interface.configuration()?.networkProfiles.array as? [CWNetworkProfile] ?? []) : []
                let known = networks.filter { network in
                    profiles.contains { $0.ssid == network.ssid && network.supportsSecurity($0.security) }
                }
                shownNames = []
                if current != nil || !known.isEmpty {
                    menu.addItem(.separator())
                    menu.addItem(.sectionHeader(title: localized("既知のネットワーク")))
                    if let current {
                        let disconnect = { [weak self, weak menu] in
                            menu?.cancelTracking()
                            self?.updateInterface { $0.disassociate() }
                        }
                        menu.deviceItem(current, symbol: "wifi", selected: true,
                                        trailingSymbol: interface.security() == .none ? nil : "lock.fill",
                                        disconnect: disconnect, action: disconnect)
                        shownNames.insert(current)
                    }
                    for network in known where network.ssid.map({ !shownNames.contains($0) }) == true {
                        addNetwork(network, to: menu)
                        if let name = network.ssid { shownNames.insert(name) }
                    }
                }
                menu.addItem(.separator())
                let entry = NSMenuItem(title: localized("ほかのネットワーク"), action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: entry.title)
                submenu.showsStateColumn = false
                entry.submenu = submenu
                menu.addItem(entry)
                otherMenu = submenu
                refreshNetworks()
                populateOtherNetworks()
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.command(localized("Wi-Fi設定…"), target: self, action: #selector(openSettings))
    }

    private func addPowerSwitch(to menu: NSMenu, on: Bool) {
        let title = NSTextField(labelWithString: "Wi-Fi")
        title.font = .boldSystemFont(ofSize: 13)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let toggle = MenuPowerSwitch()
        toggle.setButtonType(.pushOnPushOff)
        toggle.isBordered = false
        toggle.title = ""
        toggle.state = on ? .on : .off
        toggle.isEnabled = !changing
        toggle.setAccessibilityLabel("Wi-Fi")
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.target = self
        toggle.action = #selector(setPower)
        let row = NSStackView(views: [title, toggle])
        row.frame = NSRect(x: 0, y: 0, width: 286, height: 32)
        row.autoresizingMask = [.width]
        row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        row.alignment = .centerY
        row.distribution = .fill
        let item = NSMenuItem()
        item.view = row
        menu.addItem(item)
    }

    @objc private func setPower(_ sender: NSButton) {
        let on = sender.state == .on
        sender.enclosingMenuItem?.menu?.cancelTracking()
        updateInterface { try $0.setPower(on) }
    }

    private func populateOtherNetworks() {
        guard let menu = otherMenu else { return }
        menu.removeAllItems()
        if !canScan {
            if location.authorizationStatus == .notDetermined {
                menu.command(localized("位置情報へのアクセスを許可…"), target: self, action: #selector(requestLocation))
            } else {
                menu.detail(localized("ネットワーク名の表示には位置情報の許可が必要です"))
                menu.command(localized("プライバシー設定…"), target: self, action: #selector(openLocationSettings))
            }
            return
        }
        var names = shownNames
        for network in networks {
            guard let name = network.ssid, names.insert(name).inserted else { continue }
            addNetwork(network, to: menu)
        }
        if menu.items.isEmpty {
            menu.detail(localized(scanning ? "ネットワークを検索中…" : scanFailed ? "ネットワークを検索できませんでした" : "利用可能なネットワークなし"))
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refreshNetworks()
        populateOtherNetworks()
    }

    private func refreshNetworks() {
        guard canScan, otherMenu != nil, !scanning, !changing,
              lastScan.map({ Date().timeIntervalSince($0) >= 20 }) ?? true else { return }
        scanning = true
        queue.async { [weak self] in
            let found = try? CWWiFiClient.shared().interface()?.scanForNetworks(withName: nil)
            let sorted = (found ?? []).filter { $0.ssid?.isEmpty == false }.sorted { $0.rssiValue > $1.rssiValue }
            RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self] in
                guard let self else { return }
                self.networks = self.canScan ? sorted : []
                self.scanFailed = found == nil
                self.scanning = false
                self.lastScan = Date()
                self.populateOtherNetworks()
            }
        }
    }

    private func addNetwork(_ network: CWNetwork, to menu: NSMenu) {
        guard let name = network.ssid else { return }
        let open = network.supportsSecurity(.none)
        menu.deviceItem(name, symbol: "wifi", selected: false, trailingSymbol: open ? nil : "lock.fill", action: { [weak self, weak menu] in
            menu?.cancelTracking()
            if let parent = menu?.supermenu { parent.cancelTracking() }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if open {
                    self.updateInterface { try $0.associate(to: network, password: nil) }
                } else if network.supportsSecurity(.personal) {
                    self.joinPersonalNetwork(network, name: name)
                } else {
                    self.openSettings()
                }
            }
        })
    }

    private func joinPersonalNetwork(_ network: CWNetwork, name: String) {
        let dialog = NSAlert()
        dialog.messageText = localized("%@に接続", name)
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        password.placeholderString = localized("Wi-Fiパスワード")
        dialog.accessoryView = password
        dialog.window.initialFirstResponder = password
        dialog.addButton(withTitle: localized("接続"))
        dialog.addButton(withTitle: localized("キャンセル"))
        NSApp.activate()
        guard dialog.runModal() == .alertFirstButtonReturn, !password.stringValue.isEmpty else { return }
        let passphrase = password.stringValue
        updateInterface { try $0.associate(to: network, password: passphrase) }
    }

    private func updateInterface(_ update: @escaping (CWInterface) throws -> Void) {
        guard !changing else { return }
        changing = true
        queue.async { [weak self] in
            var success = false
            if let interface = CWWiFiClient.shared().interface() {
                do {
                    try update(interface)
                    success = true
                } catch {}
            }
            DispatchQueue.main.async { [weak self] in
                self?.changing = false
                self?.lastScan = nil
                self?.networks = []
                if !success { NSSound.beep() }
            }
        }
    }

    @objc private func requestLocation() { location.requestAlwaysAuthorization() }

    @objc private func openLocationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
