CONFIG ?= debug
APP := build/Quadlink.app

.PHONY: app run sweep clean

# an ad hoc signature is enough for a build that never leaves this Mac
app:
	swift build -c $(CONFIG) --product QuadlinkMac
	mkdir -p $(APP)/Contents/MacOS
	cp Info.plist $(APP)/Contents/Info.plist
	cp .build/$(CONFIG)/QuadlinkMac $(APP)/Contents/MacOS/Quadlink
	codesign --force --sign - $(APP)

run: app
	open $(APP)

sweep:
	swift build -c release --product zones-sweep
	.build/release/zones-sweep $(STEP)

clean:
	rm -rf .build build
