import Foundation
import Synchronization
import whisper

private final class StopSignal: Sendable {
    let stopped = Mutex(false)
}

public actor Transcriber {
    public init() {}

    public func transcribe(_ source: URL, model: URL) async throws -> URL {
        let stop = StopSignal()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let audio = try AudioReader(source)
            guard let context = whisper_init_from_file_with_params(model.path, whisper_context_default_params()) else {
                throw TranscriptionError.model
            }
            defer { whisper_free(context) }
            var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            params.language = nil
            params.translate = false
            params.no_context = true
            params.print_progress = false
            params.print_timestamps = false
            params.print_realtime = false
            params.abort_callback_user_data = Unmanaged.passUnretained(stop).toOpaque()
            params.abort_callback = { pointer in
                guard let pointer else { return false }
                return Unmanaged<StopSignal>.fromOpaque(pointer).takeUnretainedValue().stopped.withLock { $0 }
            }

            let window = 5 * 60 * AudioReader.sampleRate
            var samples: [Float] = []
            var paragraphs: [String] = []
            while true {
                samples += try audio.read(upTo: window + 1 - samples.count)
                guard !samples.isEmpty else { break }
                let count = min(window, samples.count)
                let result = withExtendedLifetime(stop) {
                    samples.withUnsafeBufferPointer {
                        whisper_full(context, params, $0.baseAddress, Int32(count))
                    }
                }
                try Task.checkCancellation()
                guard result == 0 else { throw TranscriptionError.inference }
                var segments = whisper_full_n_segments(context)
                var consumed = count
                let moreAudio = samples.count > window
                if moreAudio, segments > 1 {
                    // Re-decode the last segment with fresh audio rather than split a word at the boundary.
                    let start = Int(whisper_full_get_segment_t0(context, segments - 1)) * (AudioReader.sampleRate / 100)
                    if start > 0, start < count {
                        consumed = start
                        segments -= 1
                    }
                }
                let text = (0..<segments).map {
                    String(cString: whisper_full_get_segment_text(context, $0))
                }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { paragraphs.append(text) }
                guard moreAudio else { break }
                samples.removeFirst(consumed)
            }
            try Task.checkCancellation()
            guard !paragraphs.isEmpty else { throw TranscriptionError.noSpeech }
            return try TranscriptFile.save(paragraphs.joined(separator: "\n\n"), beside: source)
        } onCancel: {
            stop.stopped.withLock { $0 = true }
        }
    }
}

enum TranscriptFile {
    static func save(_ text: String, beside source: URL) throws -> URL {
        let stem = source.deletingPathExtension().lastPathComponent
        let folder = source.deletingLastPathComponent()
        let data = Data((text + "\n").utf8)
        var number = 1
        while true {
            let name = number == 1 ? stem : "\(stem) (\(number))"
            let url = folder.appending(component: name + ".txt")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                number += 1
            }
        }
    }
}

private enum TranscriptionError: LocalizedError {
    case model, inference, noSpeech

    var errorDescription: String? {
        switch self {
        case .model: "Whisper could not load its local model. Check that this Mac has enough available memory."
        case .inference: "Whisper could not finish this recording. No transcript was saved."
        case .noSpeech: "Whisper found no speech in this recording. No transcript was saved."
        }
    }
}
