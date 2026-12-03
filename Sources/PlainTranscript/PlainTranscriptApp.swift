import SwiftUI

@main
struct PlainTranscriptApp: App {
    @State private var workspace = Workspace()

    var body: some Scene {
        Window("Plain Transcript", id: "main") {
            TranscriptView(workspace: workspace)
                .task { workspace.launch() }
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Transcript…") { workspace.choose(.audio) }
                    .keyboardShortcut("n")
                Button("Open Transcript…") { workspace.choose(.text) }
                    .keyboardShortcut("o")
            }
        }
    }
}

private struct TranscriptView: View {
    let workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                status
                if let queued = workspace.queuedAudio {
                    Text("Up next: \(queued.lastPathComponent)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
            .accessibilityElement(children: .contain)

            HStack(spacing: 10) {
                Button("New Transcript…") { workspace.choose(.audio) }
                    .buttonStyle(.glassProminent)
                    .help("Choose a recording. Selecting one replaces any transcription in progress.")
                Button("Open Transcript…") { workspace.choose(.text) }
                    .buttonStyle(.glass)
                    .help("Open a saved text file in your default text editor.")
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 460, alignment: .leading)
        .alert("Couldn’t open the transcript", isPresented: Binding(
            get: { workspace.openError != nil },
            set: { if !$0 { workspace.openError = nil } }
        )) {
            Button("OK") { workspace.openError = nil }
        } message: {
            Text(workspace.openError ?? "")
        }
    }

    @ViewBuilder private var status: some View {
        switch workspace.phase {
        case .checking:
            heading("Getting ready", icon: "waveform")
            detail("Checking the Whisper model on this Mac.")
        case .downloading(let progress):
            heading("Setting up this Mac", icon: "arrow.down.circle")
            detail("Downloading Whisper (488 MB). After setup, no internet connection is needed.")
            ProgressView(progress).progressViewStyle(.linear).accessibilityLabel("Model download")
        case .verifying:
            heading("Checking the download", icon: "checkmark.shield")
            detail("Verifying the model before opening your recording.")
        case .ready:
            heading("Audio to text", icon: "waveform")
            detail("Choose a recording or Voice Memo. Its text will be saved in the same folder.")
        case .transcribing(let audio):
            heading("Transcribing…", icon: "waveform")
            detail(audio.lastPathComponent).lineLimit(1).truncationMode(.middle)
            ProgressView().progressViewStyle(.linear).accessibilityLabel("Transcribing audio")
        case .saved(let output):
            heading("Transcript saved", icon: "text.document")
            Button(output.lastPathComponent) { workspace.openText(output) }
                .buttonStyle(.link).lineLimit(1).truncationMode(.middle)
                .help("Open \(output.path)")
            detail("Saved beside your recording.")
        case .setupFailed(let message):
            heading("Setup couldn’t finish", icon: "arrow.down.circle")
            detail(message)
            Button("Retry Setup") { workspace.prepare() }.buttonStyle(.link)
        case .failed(let message):
            heading("Transcription couldn’t finish", icon: "waveform")
            detail(message)
        }
    }

    private func heading(_ title: LocalizedStringKey, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func detail(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
