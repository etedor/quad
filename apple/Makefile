CONFIG ?= release
# the SwiftUI app; PRODUCT=QuadlinkMac builds the AppKit one until it is removed
PRODUCT ?= Quadlink
APP := build/Quadlink.app

.PHONY: app run sweep bench bench-accept clean

# an ad hoc signature is enough for a build that never leaves this Mac
app:
	swift build -c $(CONFIG) --product $(PRODUCT)
	mkdir -p $(APP)/Contents/MacOS
	cp Info.plist $(APP)/Contents/Info.plist
	cp .build/$(CONFIG)/$(PRODUCT) $(APP)/Contents/MacOS/Quadlink
	codesign --force --sign - $(APP)

run: app
	open $(APP)

sweep:
	swift build -c release --product zones-sweep
	.build/release/zones-sweep $(STEP)

bench:
	python3 bench/bench.py

bench-accept:
	@test -n "$(REASON)" || { echo 'set REASON="why the baseline moves"'; exit 1; }
	python3 bench/bench.py --accept "$(REASON)"

clean:
	rm -rf .build build
