.PHONY: all
all: Rich\ Menu\ Bar\ Items.app/Contents/MacOS/RichMenuBarItems

SOURCES := main.swift TopPanel.swift Dashboard.swift Settings.swift MetricMenu.swift CodexUsage.swift Metrics.swift SMCSensors.swift BatteryHistory.swift Localization.swift AudioControls.swift BluetoothControls.swift SoundDeviceMenuRow.swift WiFiControls.swift

Rich\ Menu\ Bar\ Items.app/Contents/MacOS/RichMenuBarItems: $(SOURCES) Makefile Info.plist $(wildcard Resources/*.lproj/*.strings)
	mkdir -p "Rich Menu Bar Items.app/Contents/MacOS"
	mkdir -p "Rich Menu Bar Items.app/Contents/Resources"
	cp -R Resources/*.lproj "Rich Menu Bar Items.app/Contents/Resources/"
	cp Info.plist "Rich Menu Bar Items.app/Contents/"
	swiftc -O -module-cache-path /tmp/rich-menu-bar-items-swift-cache $(SOURCES) -o "$@"
	codesign --force --sign - "Rich Menu Bar Items.app"

.PHONY: test
test:
	swiftc -module-cache-path /tmp/rich-menu-bar-items-swift-cache $(filter-out main.swift,$(SOURCES)) Tests/main.swift -o /tmp/rich-menu-bar-items-tests
	/tmp/rich-menu-bar-items-tests
