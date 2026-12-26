APP := Rich Menu Bar Items.app
SOURCES := $(wildcard Sources/*.swift)
FLAGS := -module-cache-path .build/module-cache -target $(shell uname -m)-apple-macosx15.0

.PHONY: all test run
all: Rich\ Menu\ Bar\ Items.app/Contents/MacOS/RichMenuBarItems

Rich\ Menu\ Bar\ Items.app/Contents/MacOS/RichMenuBarItems: $(SOURCES) Makefile Info.plist $(wildcard Resources/*.lproj/*.strings)
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	swiftc $(FLAGS) -O $(SOURCES) -o "$@"
	cp -R Resources/*.lproj "$(APP)/Contents/Resources/"
	cp Info.plist "$(APP)/Contents/"
	codesign --force --sign - "$(APP)"

run: all
	open "$(APP)"

test:
	mkdir -p .build
	swiftc $(FLAGS) $(filter-out Sources/main.swift,$(SOURCES)) Tests/main.swift -o .build/tests
	.build/tests
