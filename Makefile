.PHONY: all
all: DynamicSea.app/Contents/MacOS/DynamicSea

DynamicSea: main.swift DynamicSea.swift Dashboard.swift Settings.swift Metrics.swift Localization.swift
	swiftc -O -module-cache-path /tmp/dynamic-sea-swift-cache $^ -o $@

DynamicSea.app/Contents/MacOS/DynamicSea: DynamicSea Info.plist $(wildcard Resources/*.lproj/*.strings)
	mkdir -p DynamicSea.app/Contents/MacOS
	mkdir -p DynamicSea.app/Contents/Resources
	cp -R Resources/*.lproj DynamicSea.app/Contents/Resources/
	cp Info.plist DynamicSea.app/Contents/
	cp DynamicSea $@
	codesign --force --sign - DynamicSea.app
