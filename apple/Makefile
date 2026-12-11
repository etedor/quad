CONFIG ?= release
# the app the bundle carries
PRODUCT ?= Quad
APP := build/Quad.app

.PHONY: app run playground tv-project tv tv-install tv-test ios ios-install ios-test sweep bench bench-accept clean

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

# the Apple TV app: XcodeGen writes Quad.xcodeproj from project.yml, and xcodebuild signs with
# the team in QUAD_TEAM (automatic signing; a free Apple ID's personal team works)
# the Apple TVs, by UDID, which xcodebuild and devicectl find a network-paired TV by reliably:
# TV=office (Apple TV 4K, A10X) or TV=living-room (Apple TV 4K, 3rd generation); or TV_ID=<udid>
OFFICE_TV := 06706d2ef8375b2a528280cc2a8ab5e719e1b3ea
LIVING_ROOM_TV := 19c319555ac3cd1fb6c5949499f468cf14bd94df
TV ?= office
TV_ID ?= $(if $(filter living-room,$(TV)),$(LIVING_ROOM_TV),$(OFFICE_TV))
# a build per device: a free team's profile lists only the devices registered when it was made,
# and an app signed for one TV fails to install on another ("This provisioning profile cannot
# be installed on this device")
TV_APP = .build/tv-$(TV_ID)/Build/Products/Release-appletvos/Quad.app

# fails unless the app's embedded profile lists the device: $(call profile-lists,app,udid)
profile-lists = security cms -D -i $(1)/embedded.mobileprovision | plutil -extract ProvisionedDevices json -o - - \
	| grep -q '"$(2)"' || { echo '$(1) is not provisioned for $(2)'; exit 1; }

tv-project:
	nix run nixpkgs#xcodegen -- generate --spec project.yml

tv: tv-project
	@test -n "$(QUAD_TEAM)" || { echo 'set QUAD_TEAM to the signing team ID'; exit 1; }
	# the device destination lets a free team register the TV and get its 7-day profile
	xcodebuild -project Quad.xcodeproj -scheme QuadTV -destination 'platform=tvOS,id=$(TV_ID)' \
		-configuration Release -derivedDataPath .build/tv-$(TV_ID) \
		-allowProvisioningUpdates -allowProvisioningDeviceRegistration \
		QUAD_TEAM=$(QUAD_TEAM) build

tv-install: tv
	$(call profile-lists,$(TV_APP),$(TV_ID))
	xcrun devicectl device install app --device $(TV_ID) $(TV_APP)
	xcrun devicectl device process launch --device $(TV_ID) net.et42.quad

# the iOS app, signed the same way; IOS_ID is the iPhone's UDID from `xcrun devicectl list devices`
IOS_APP = .build/ios-$(IOS_ID)/Build/Products/Release-iphoneos/Quad.app
IOS_ID ?=

ios: tv-project
	@test -n "$(QUAD_TEAM)" || { echo 'set QUAD_TEAM to the signing team ID'; exit 1; }
	@test -n "$(IOS_ID)" || { echo 'set IOS_ID to the device UDID'; exit 1; }
	xcodebuild -project Quad.xcodeproj -scheme QuadiOS -destination 'platform=iOS,id=$(IOS_ID)' \
		-configuration Release -derivedDataPath .build/ios-$(IOS_ID) \
		-allowProvisioningUpdates -allowProvisioningDeviceRegistration \
		QUAD_TEAM=$(QUAD_TEAM) build

ios-install: ios
	$(call profile-lists,$(IOS_APP),$(IOS_ID))
	xcrun devicectl device install app --device $(IOS_ID) $(IOS_APP)
	xcrun devicectl device process launch --device $(IOS_ID) net.et42.quad

# the iOS UI tests tap the wall in the simulator: a tap shows the controls, a label opens its menu
IOS_SIM ?= iPhone 18 Pro
ios-test: tv-project
	xcodebuild test -project Quad.xcodeproj -scheme QuadiOS \
		-destination 'platform=iOS Simulator,name=$(IOS_SIM)' -derivedDataPath .build/iossim \
		CODE_SIGNING_ALLOWED=NO; status=$$?; \
	xcrun simctl shutdown all; exit $$status

# the tvOS UI tests swipe with the Siri Remote in the simulator: focus between labels and bar
TV_SIM ?= Apple TV 4K (4th generation)
tv-test: tv-project
	xcodebuild test -project Quad.xcodeproj -scheme QuadTV \
		-destination 'platform=tvOS Simulator,name=$(TV_SIM)' -derivedDataPath .build/tvsim \
		CODE_SIGNING_ALLOWED=NO; status=$$?; \
	xcrun simctl shutdown all; exit $$status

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
