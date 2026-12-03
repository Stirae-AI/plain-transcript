# Plain Transcript

Transcribe recordings on your Mac, including `.m4a` files exported from Apple Voice Memos. Choose `Meeting.m4a` and the app saves `Meeting.txt` beside it without overwriting existing files.

If the [Whisper model](https://github.com/Stirae-AI/stirae-model-artifacts/releases/tag/whisper-80da2d8b) is missing or damaged, the app asks before downloading it (488 MB). Once verified, setup is skipped on future launches. [whisper.cpp](https://github.com/ggml-org/whisper.cpp) transcribes offline; your audio stays on your Mac.

Click **Transcribe Audio File** to choose a recording and see its transcription progress. When the text is saved, a separate window lets you **Show in Finder** or **Transcribe Another File**.

## Install

Download the Mac app from [GitHub Releases](https://github.com/Stirae-AI/plain-transcript/releases), unzip it, and move **Plain Transcript** to Applications. It requires macOS 26 or later.

Version 1.0.0 is not Developer ID–signed or notarized by Apple, so Gatekeeper may block it. You can also build from source.

## Build and run

Requires macOS 26 or later and Xcode 26 or later with Swift 6.2+.

```sh
make build
open "build/Plain Transcript.app"
```

Run `make test` for local tests or `make test-transcription` to test with the downloaded model.
