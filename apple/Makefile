CONFIG ?= release
# the app the bundle carries
PRODUCT ?= Quad
APP := build/Quad.app

.PHONY: app run playground sweep bench bench-accept clean

# an ad hoc signature is enough for a build that never leaves this Mac
app:
	swift build -c $(CONFIG) --product $(PRODUCT)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp Info.plist $(APP)/Contents/Info.plist
	cp .build/$(CONFIG)/$(PRODUCT) $(APP)/Contents/MacOS/Quad
	# the Liquid Glass icon: Assets.car for macOS 26, AppIcon.icns for older readers
	xcrun actool Resources/AppIcon.icon --compile $(APP)/Contents/Resources \
		--platform macosx --minimum-deployment-target 26.0 --target-device mac \
		--app-icon AppIcon --output-partial-info-plist .build/AppIcon-partial.plist \
		--output-format human-readable-text --errors --warnings
	codesign --force --sign - $(APP)

run: app
	open $(APP)

playground:
	swift build -c $(CONFIG) --product QuadPlayground
	mkdir -p build/QuadPlayground.app/Contents/MacOS
	cp PlaygroundInfo.plist build/QuadPlayground.app/Contents/Info.plist
	cp .build/$(CONFIG)/QuadPlayground build/QuadPlayground.app/Contents/MacOS/QuadPlayground
	codesign --force --sign - build/QuadPlayground.app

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
