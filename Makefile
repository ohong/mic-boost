APP_NAME := MicBoost.app
BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/$(APP_NAME)

.PHONY: build install uninstall clean

build:
	@mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	@cp Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	swiftc -O -parse-as-library \
		-framework AppKit \
		-framework SwiftUI \
		-framework CoreAudio \
		-framework AudioToolbox \
		Sources/MicBoostApp.swift \
		-o $(APP_BUNDLE)/Contents/MacOS/MicBoost
	@codesign --force --sign - $(APP_BUNDLE) >/dev/null 2>&1 || true
	@echo "Built $(APP_BUNDLE)"

install:
	@./install.sh

uninstall:
	@./uninstall.sh

clean:
	@rm -rf $(BUILD_DIR)
