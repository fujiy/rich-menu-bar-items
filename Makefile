.PHONY: all
all: Rich\ Menu\ Bar\ Items.app/Contents/MacOS/RichMenuBarItems

DynamicSea: main.swift DynamicSea.swift Dashboard.swift Settings.swift Metrics.swift Localization.swift
	swiftc -O -module-cache-path /tmp/dynamic-sea-swift-cache $^ -o $@

Rich\ Menu\ Bar\ Items.app/Contents/MacOS/RichMenuBarItems: DynamicSea Info.plist $(wildcard Resources/*.lproj/*.strings)
	mkdir -p "Rich Menu Bar Items.app/Contents/MacOS"
	mkdir -p "Rich Menu Bar Items.app/Contents/Resources"
	cp -R Resources/*.lproj "Rich Menu Bar Items.app/Contents/Resources/"
	cp Info.plist "Rich Menu Bar Items.app/Contents/"
	cp DynamicSea "$@"
	codesign --force --sign - "Rich Menu Bar Items.app"
