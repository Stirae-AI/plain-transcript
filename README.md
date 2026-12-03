# Plain Transcript

Transcribe recordings on your Mac, including `.m4a` files exported from Apple Voice Memos. Choose `Meeting.m4a` and the app saves `Meeting.txt` beside it without overwriting existing files.

On first launch, the app downloads [Stirae-AI’s multilingual Whisper model](https://github.com/Stirae-AI/stirae-model-artifacts/releases/tag/whisper-80da2d8b) (488 MB). After that, [whisper.cpp](https://github.com/ggml-org/whisper.cpp) transcribes offline. Your audio stays on your Mac.

## Build and run

Requires macOS 26 or later and Xcode 26 or later with Swift 6.2+.

```sh
make build
open "build/Plain Transcript.app"
```

Run `make test` for local tests or `make test-transcription` to test with the downloaded model.
