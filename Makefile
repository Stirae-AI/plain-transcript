SWIFT := xcrun --sdk macosx swift
BIN = $(shell $(SWIFT) build -c release --show-bin-path)
APP := build/Plain Transcript.app

.PHONY: build run test test-transcription

build:
	$(SWIFT) build -c release --product PlainTranscript --disable-local-rpath
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Frameworks" "$(APP)/Contents/Resources"
	install -m 755 "$(BIN)/PlainTranscript" "$(APP)/Contents/MacOS/PlainTranscript"
	ditto "$(BIN)/whisper.framework" "$(APP)/Contents/Frameworks/whisper.framework"
	install -m 644 Support/Info.plist "$(APP)/Contents/Info.plist"
	xcrun actool Support/AppIcon.icon --compile "$(APP)/Contents/Resources" --platform macosx \
		--minimum-deployment-target 26.0 --target-device mac --app-icon AppIcon \
		--output-partial-info-plist build/IconInfo.plist --output-format human-readable-text
	/usr/libexec/PlistBuddy -c "Merge build/IconInfo.plist" "$(APP)/Contents/Info.plist"
	install -m 644 Support/ThirdPartyNotices.txt "$(APP)/Contents/Resources/ThirdPartyNotices.txt"
	codesign --force --sign - "$(APP)/Contents/Frameworks/whisper.framework"
	codesign --force --sign - "$(APP)"
	codesign --verify --strict --deep "$(APP)"

run: build
	open "$(APP)"

test:
	$(SWIFT) test

test-transcription:
	PLAIN_TRANSCRIPT_INTEGRATION=1 $(SWIFT) test --filter transcribesVoiceMemo
