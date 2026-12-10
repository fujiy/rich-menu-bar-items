.PHONY: all
all: DynamicSea.app/Contents/MacOS/DynamicSea

DynamicSea: main.swift DynamicSea.swift Dashboard.swift Settings.swift Metrics.swift
	swiftc -O -module-cache-path /tmp/dynamic-sea-swift-cache $^ -o $@

DynamicSea.app/Contents/MacOS/DynamicSea: DynamicSea Info.plist
	mkdir -p DynamicSea.app/Contents/MacOS
	cp Info.plist DynamicSea.app/Contents/
	cp DynamicSea $@
	codesign --force --sign - DynamicSea.app
