import AVFAudio
import Foundation
import Observation
import Synchronization
import Testing
@testable import PlainTranscript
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
    let reused = try await store.download { _ in Issue.record("Tried to download a verified model") }
    #expect(reused == installed)
}

@MainActor @Test(arguments: [false, true])
func checkingForModelDoesNotStartADownload(corrupt: Bool) async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let remote = root.appending(path: "upstream/model.bin")
    let directory = root.appending(component: "Models")
    let store = ModelStore(directory: directory, asset: ModelAsset(
        remote: remote, bytes: 3, sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    ))
    if corrupt {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: directory.appending(component: "model.bin"))
    }
    let workspace = Workspace(store: store)
    await workspace.launch()
    #expect(try await store.installedModel() == nil)
    #expect(workspace.phase == .needsConsent && workspace.errorMessage == nil)
    workspace.chooseAudio()
    #expect(!workspace.isChoosingAudio)
    workspace.notNow()
    #expect(workspace.phase == .deferred)
    workspace.chooseAudio()
    #expect(workspace.phase == .needsConsent && !workspace.isChoosingAudio)
    await workspace.approveDownload()
    #expect(workspace.phase == .needsConsent && workspace.errorMessage != nil)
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
    #expect(abs(reader.totalSamples - Double(samples.count)) < 400)
    #expect(samples.contains { $0 > 0.1 })
    #expect(try reader.read(upTo: 100).isEmpty)
}

@Test func progressDoesNotRestartForOverlappingWindowsOrFinishBeforeSaving() {
    let overall = Progress(totalUnitCount: 100)
    let first = WindowProgress(overall, totalSamples: 160_000, start: 0, count: 96_000)
    first.advance(to: 50)
    #expect(overall.completedUnitCount == 30)
    first.advance(to: 100)
    let overlap = WindowProgress(overall, totalSamples: 160_000, start: 80_000, count: 80_000)
    overlap.advance(to: 0)
    #expect(overall.completedUnitCount == 60)
    overlap.advance(to: 50)
    #expect(overall.completedUnitCount == 75)
    overlap.advance(to: 100)
    #expect(!overall.isFinished)
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["PLAIN_TRANSCRIPT_INTEGRATION"] == "1"))
func transcribesVoiceMemo() async throws {
    let root = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ModelStore(directory: root.appending(component: "Models"))
    let first = Workspace(store: store)
    await first.launch()
    try #require(first.phase == .needsConsent)
    let download = Task<Progress?, Never> { @MainActor in
        for await phase in Observations({ first.phase }) {
            switch phase {
            case .downloading(let progress?): return progress
            case .ready: return nil
            default: continue
            }
        }
        return nil
    }
    defer { download.cancel() }
    await first.approveDownload()
    try #require(first.phase == .ready, "\(first.errorMessage ?? "Setup did not finish")")
    let downloadProgress = try #require(await download.value)
    #expect(downloadProgress.fractionCompleted == 1)
    #expect(!first.isChoosingAudio)

    let reopened = Workspace(store: store)
    await reopened.launch()
    #expect(reopened.phase == .ready && !reopened.isChoosingAudio)
    reopened.chooseAudio()
    #expect(reopened.isChoosingAudio)
    reopened.isChoosingAudio = false
    let model = try #require(try await store.installedModel())
    let engine = Transcriber()
    let sentence = "The red bicycle is parked beside the kitchen window."
    for codec in ["aac", "alac"] {
        let spoken = root.appending(component: "speech-\(codec).aiff")
        let audio = root.appending(component: "Memo \(codec).m4a")
        // The longer clip crosses Whisper's decoding intervals and must report intermediate progress.
        let speech = Array(repeating: sentence, count: codec == "alac" ? 24 : 1).joined(separator: " ")
        try run("/usr/bin/say", ["-v", "Samantha", "-o", spoken.path, speech])
        try run("/usr/bin/afconvert", ["-f", "m4af", "-d", codec, spoken.path, audio.path])
        let output: URL
        if codec == "aac" {
            output = try #require(await reopened.transcribe(audio))
            #expect(reopened.phase == .ready)
        } else {
            let readings = Mutex<[Int64]>([])
            let observation = Mutex<NSKeyValueObservation?>(nil)
            output = try await engine.transcribe(audio, model: model) { progress in
                let token = progress.observe(\.completedUnitCount, options: [.initial, .new]) { _, change in
                    if let units = change.newValue { readings.withLock { $0.append(units) } }
                }
                observation.withLock { $0 = token }
            }
            observation.withLock { $0?.invalidate() }
            let values = readings.withLock { $0 }
            #expect(values.first == 0 && values.last == 100)
            #expect(values.contains { (1..<99).contains($0) })
            #expect(values == values.sorted())
        }
        #expect(output == audio.deletingPathExtension().appendingPathExtension("txt"))
        let text = try String(contentsOf: output, encoding: .utf8).lowercased()
        #expect(text.contains("bicycle") && text.contains("kitchen window"))
    }
    let missingAudio = root.appending(component: "missing.m4a")
    #expect(await reopened.transcribe(missingAudio) == nil)
    #expect(reopened.errorMessage != nil && reopened.phase == .ready)
}
