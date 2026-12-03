import AVFAudio
import Foundation
import Synchronization
import Testing
@testable import TranscriptKit

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func run(_ executable: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(filePath: executable)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: executable, code: Int(process.terminationStatus))
    }
}

@Test func verifiesModelBeforeInstallingAndReusesItOffline() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(component: "Models")
    let store = ModelStore(directory: directory, asset: ModelAsset(
        remote: URL(string: "https://example.invalid/small.bin")!, bytes: 3,
        sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    ))
    let download = root.appending(component: "download")
    try Data("abc".utf8).write(to: download)
    let installed = try await store.install(download)
    for invalid in ["ab", "bad"] {
        try Data(invalid.utf8).write(to: download)
        await #expect(throws: (any Error).self) { try await store.install(download) }
        #expect(try Data(contentsOf: installed) == Data("abc".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["small.bin"])
    }
    let reused = try await store.prepare { _ in Issue.record("Tried to download a verified model") }
    #expect(reused == installed)
}

@Test func savesUTF8BesideTheRecordingWithoutOverwriting() throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let audio = root.appending(component: "Notes.v2.m4a")
    let first = try TranscriptFile.save("Déjà enregistré.", beside: audio)
    let second = try TranscriptFile.save("A second transcript.", beside: audio)
    #expect(first == root.appending(component: "Notes.v2.txt"))
    #expect(second == root.appending(component: "Notes.v2 (2).txt"))
    #expect(try String(contentsOf: first, encoding: .utf8) == "Déjà enregistré.\n")
    #expect(try String(contentsOf: second, encoding: .utf8) == "A second transcript.\n")
}

@Test(arguments: ["aac", "alac"])
func decodesStereoM4AIntoWhisperSamples(codec: String) throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let wav = root.appending(component: "stereo.wav")
    let memo = root.appending(component: "Memo.m4a")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
    pcm.frameLength = 48_000
    let channels = try #require(pcm.floatChannelData)
    for i in 0..<48_000 {
        channels[0][i] = 0
        channels[1][i] = 0.6 * sin(2 * .pi * 440 * Float(i) / 48_000)
    }
    var fileSettings = format.settings
    fileSettings[AVLinearPCMIsNonInterleaved] = false
    let file = try AVAudioFile(forWriting: wav, settings: fileSettings)
    try file.write(from: pcm)
    file.close()
    try run("/usr/bin/afconvert", ["-f", "m4af", "-d", codec, wav.path, memo.path])
    let reader = try AudioReader(memo)
    let samples = try reader.read(upTo: 4_000) + reader.read(upTo: 20_000)
    #expect(abs(samples.count - 16_000) < 400)
    #expect(samples.contains { $0 > 0.1 })
    #expect(try reader.read(upTo: 100).isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PLAIN_TRANSCRIPT_INTEGRATION"] == "1"))
func transcribesVoiceMemo() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ModelStore(directory: root.appending(component: "Models"))
    let download = Mutex<Progress?>(nil)
    let model = try await store.prepare { status in
        if case .downloading(let progress) = status {
            download.withLock { $0 = progress }
        }
    }
    let progress = try #require(download.withLock { $0 })
    #expect(progress.fractionCompleted == 1)
    let engine = Transcriber()
    let spoken = root.appending(component: "speech.aiff")
    try run("/usr/bin/say", ["-v", "Samantha", "-o", spoken.path,
                             "The red bicycle is parked beside the kitchen window."])
    for codec in ["aac", "alac"] {
        let audio = root.appending(component: "Memo \(codec).m4a")
        try run("/usr/bin/afconvert", ["-f", "m4af", "-d", codec, spoken.path, audio.path])
        let output = try await engine.transcribe(audio, model: model)
        #expect(output == audio.deletingPathExtension().appendingPathExtension("txt"))
        let text = try String(contentsOf: output, encoding: .utf8).lowercased()
        #expect(text.contains("bicycle") && text.contains("kitchen window"))
    }
}
