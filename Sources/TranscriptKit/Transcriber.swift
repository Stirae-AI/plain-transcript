import Foundation
import Synchronization
import whisper

private final class StopSignal: Sendable {
    let stopped = Mutex(false)
}

final class WindowProgress {
    let overall: Progress
    let totalSamples: Double
    let start: Int64
    let count: Int

    init(_ overall: Progress, totalSamples: Double, start: Int64, count: Int) {
        self.overall = overall
        self.totalSamples = totalSamples
        self.start = start
        self.count = count
    }

    func advance(to percent: Int32) {
        guard totalSamples > 0 else { return }
        let position = Double(start) + Double(count) * Double(percent) / 100
        // Windows can overlap. Never move backwards or report 100% before the file is saved.
        let units = Int64(min(99, 100 * position / totalSamples))
        if units > overall.completedUnitCount { overall.completedUnitCount = units }
    }
}

public actor Transcriber {
    public init() {}

    public func transcribe(_ source: URL, model: URL,
                           onLoad: @Sendable (Progress) -> Void = { _ in }) async throws -> URL {
        let stop = StopSignal()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let audio = try AudioReader(source)
            let progress = Progress(totalUnitCount: 100)
            onLoad(progress)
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
            params.progress_callback = { _, _, percent, pointer in
                guard let pointer else { return }
                Unmanaged<WindowProgress>.fromOpaque(pointer).takeUnretainedValue().advance(to: percent)
            }

            let window = 5 * 60 * AudioReader.sampleRate
            var samples: [Float] = []
            var paragraphs: [String] = []
            var start: Int64 = 0
            while true {
                samples += try audio.read(upTo: window + 1 - samples.count)
                guard !samples.isEmpty else { break }
                let count = min(window, samples.count)
                let meter = WindowProgress(progress, totalSamples: audio.totalSamples, start: start, count: count)
                params.progress_callback_user_data = Unmanaged.passUnretained(meter).toOpaque()
                let result = withExtendedLifetime((stop, meter)) {
                    samples.withUnsafeBufferPointer {
                        whisper_full(context, params, $0.baseAddress, Int32(count))
                    }
                }
                try Task.checkCancellation()
                guard result == 0 else { throw TranscriptionError.inference }
                meter.advance(to: 100)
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
                start += Int64(consumed)
                samples.removeFirst(consumed)
            }
            try Task.checkCancellation()
            guard !paragraphs.isEmpty else { throw TranscriptionError.noSpeech }
            let output = try TranscriptFile.save(paragraphs.joined(separator: "\n\n"), beside: source)
            progress.completedUnitCount = progress.totalUnitCount
            return output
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
