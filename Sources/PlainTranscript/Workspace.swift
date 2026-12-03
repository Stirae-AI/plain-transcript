import Foundation
import Observation
import TranscriptKit

enum Phase: Equatable {
    case checking, needsConsent, deferred, downloading(Progress?), verifying, ready
    case loading(URL), transcribing(URL, Progress)
}

@MainActor @Observable
final class Workspace {
    private(set) var phase: Phase = .checking
    var isChoosingAudio = false
    var errorMessage: String?

    private let store: ModelStore
    private let engine = Transcriber()

    init(store: ModelStore = ModelStore()) {
        self.store = store
    }

    func launch() async {
        guard phase == .checking else { return }
        do {
            phase = try await store.installedModel() == nil ? .needsConsent : .ready
        } catch is CancellationError {
            // A reopened window will repeat the local check.
        } catch {
            phase = .needsConsent
            errorMessage = error.localizedDescription
        }
    }

    func notNow() {
        guard phase == .needsConsent else { return }
        phase = .deferred
    }

    func approveDownload() async {
        guard phase == .needsConsent else { return }
        phase = .downloading(nil)
        do {
            _ = try await store.download { update in
                Task { @MainActor in
                    guard case .downloading = self.phase else { return }
                    switch update {
                    case .downloading(let progress): self.phase = .downloading(progress)
                    case .verifying: self.phase = .verifying
                    }
                }
            }
            phase = .ready
        } catch {
            phase = .needsConsent
            errorMessage = error.localizedDescription
        }
    }

    var canChooseAudio: Bool { phase == .ready || phase == .deferred }

    func chooseAudio() {
        switch phase {
        case .ready: isChoosingAudio = true
        case .deferred: phase = .needsConsent
        default: break
        }
    }

    func transcribe(_ audio: URL) async -> URL? {
        guard phase == .ready else { return nil }
        phase = .loading(audio)
        let scoped = audio.startAccessingSecurityScopedResource()
        defer { if scoped { audio.stopAccessingSecurityScopedResource() } }
        do {
            guard let model = try await store.installedModel() else {
                phase = .needsConsent
                return nil
            }
            let output = try await engine.transcribe(audio, model: model) { progress in
                Task { @MainActor in
                    guard self.phase == .loading(audio) else { return }
                    self.phase = .transcribing(audio, progress)
                }
            }
            phase = .ready
            return output
        } catch {
            phase = .ready
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
