import AppKit
import Observation
import TranscriptKit
import UniformTypeIdentifiers

enum Phase {
    case checking, downloading(Progress), verifying, ready
    case transcribing(URL), saved(URL)
    case setupFailed(String), failed(String)
}

@MainActor @Observable
final class Workspace {
    enum Picker { case audio, text }

    private(set) var phase: Phase = .checking
    private(set) var queuedAudio: URL?
    var openError: String?

    private let store = ModelStore()
    private let engine = Transcriber()
    private var model: URL?
    private var started = false
    private var automaticallyChooseAudio = true
    private var panel: NSOpenPanel?
    private var job: Task<Void, Never>?

    func launch() {
        guard !started else { return }
        started = true
        prepare()
    }

    func prepare() {
        phase = .checking
        Task {
            do {
                model = try await store.prepare { [weak self] update in
                    Task { @MainActor in
                        guard let self, self.model == nil else { return }
                        if case .setupFailed = self.phase { return }
                        switch update {
                        case .downloading(let progress): self.phase = .downloading(progress)
                        case .verifying: self.phase = .verifying
                        }
                    }
                }
                phase = .ready
                if let queuedAudio {
                    self.queuedAudio = nil
                    start(queuedAudio)
                } else if automaticallyChooseAudio {
                    choose(.audio)
                }
            } catch {
                phase = .setupFailed(error.localizedDescription)
            }
        }
    }

    func choose(_ kind: Picker) {
        guard panel == nil else { return }
        automaticallyChooseAudio = false
        let picker = NSOpenPanel()
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        switch kind {
        case .audio:
            picker.title = "Choose a Recording"
            picker.prompt = "Transcribe"
            picker.allowedContentTypes = [.mpeg4Audio, .audio]
        case .text:
            picker.title = "Open a Transcript"
            picker.allowedContentTypes = [.plainText]
            picker.directoryURL = UserDefaults.standard.url(forKey: "lastTranscriptFolder")
        }
        panel = picker
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            self.panel = nil
            guard response == .OK, let url = picker.url else { return }
            switch kind {
            case .audio: self.start(url)
            case .text: self.openText(url)
            }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            picker.beginSheetModal(for: window, completionHandler: completion)
        } else {
            picker.begin(completionHandler: completion)
        }
    }

    private func start(_ audio: URL) {
        guard let model else {
            queuedAudio = audio
            if case .setupFailed = phase { prepare() }
            return
        }
        job?.cancel()
        phase = .transcribing(audio)
        job = Task {
            do {
                let output = try await engine.transcribe(audio, model: model)
                try Task.checkCancellation()
                UserDefaults.standard.set(output.deletingLastPathComponent(), forKey: "lastTranscriptFolder")
                phase = .saved(output)
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(error.localizedDescription)
            }
            job = nil
        }
    }

    func openText(_ url: URL) {
        Task {
            do {
                _ = try await NSWorkspace.shared.open(url, configuration: .init())
            } catch {
                openError = error.localizedDescription
            }
        }
    }
}
