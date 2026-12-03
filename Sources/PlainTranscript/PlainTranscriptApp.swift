import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

@main
struct PlainTranscriptApp: App {
    @State private var workspace = Workspace()

    var body: some Scene {
        Window("Plain Transcript", id: "main") {
            TranscriptView(workspace: workspace)
                .task { await workspace.launch() }
        }
        .windowResizability(.contentSize)

        WindowGroup("Transcript Saved", id: "result", for: URL.self) { $output in
            if let output {
                ResultView(output: output, workspace: workspace)
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .windowResizability(.contentSize)
        .commandsRemoved()
    }
}

private struct TranscriptView: View {
    @Bindable var workspace: Workspace
    @Environment(\.openWindow) private var openWindow

    private static let cover: NSImage? = {
        let image = NSImage(data: Data(PackageResources.TranscriptCover_svg))
        if image == nil { Logger().error("Could not decode the embedded transcript cover.") }
        return image
    }()

    var body: some View {
        let showsCover = workspace.phase == .checking || workspace.canChooseAudio
        VStack(spacing: 14) {
            switch workspace.phase {
            case .checking, .deferred, .ready:
                Button("Transcribe Audio File") { workspace.chooseAudio() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut("o")
                    .disabled(!workspace.canChooseAudio)
            case .needsConsent:
                Text("Download Whisper?").font(.title2.weight(.semibold))
                Text("Plain Transcript needs a one-time 488 MB model download. Your recordings stay on this Mac.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                HStack {
                    Button("Not Now") { workspace.notNow() }.buttonStyle(.glass)
                    Button("Download") { Task { await workspace.approveDownload() } }
                        .buttonStyle(.glassProminent)
                }
            case .downloading(let progress):
                Text("Downloading Whisper").font(.headline)
                if let progress {
                    ProgressView(progress).progressViewStyle(.linear)
                } else {
                    ProgressView().accessibilityLabel("Starting download")
                }
            case .verifying:
                ProgressView("Verifying the download…")
            case .loading(let audio):
                ProgressView("Opening \(audio.lastPathComponent)…")
            case .transcribing(let audio, let progress):
                Text("Transcribing \(audio.lastPathComponent)").font(.headline)
                    .lineLimit(1).truncationMode(.middle)
                ProgressView(progress).progressViewStyle(.linear).accessibilityLabel("Transcription progress")
            }
        }
        .controlSize(.large)
        .padding(28)
        .frame(width: 420, height: showsCover ? 260 : nil, alignment: .bottom)
        .background {
            if showsCover {
                Color(nsColor: .windowBackgroundColor)
                    .overlay {
                        if let cover = Self.cover {
                            Image(nsImage: cover).resizable().scaledToFill()
                        }
                    }
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .allowsWindowActivationEvents()
                    .accessibilityHidden(true)
            }
        }
        .fileImporter(isPresented: $workspace.isChoosingAudio, allowedContentTypes: [.mpeg4Audio, .audio]) { result in
            switch result {
            case .success(let audio):
                Task {
                    if let output = await workspace.transcribe(audio) {
                        openWindow(id: "result", value: output)
                    }
                }
            case .failure(let error as CocoaError) where error.code == .userCancelled:
                break
            case .failure(let error):
                workspace.errorMessage = error.localizedDescription
            }
        }
        .alert("Plain Transcript", isPresented: Binding(
            get: { workspace.errorMessage != nil },
            set: { if !$0 { workspace.errorMessage = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(workspace.errorMessage ?? "")
        }
    }
}

private struct ResultView: View {
    let output: URL
    let workspace: Workspace
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        VStack(spacing: 12) {
            Label("Transcript saved", systemImage: "checkmark.circle")
                .font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(output.lastPathComponent).foregroundStyle(.secondary)
                .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            HStack {
                Button("Transcribe Another File") {
                    openWindow(id: "main")
                    dismissWindow(id: "result", value: output)
                    workspace.chooseAudio()
                }
                .buttonStyle(.glassProminent).disabled(!workspace.canChooseAudio)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                    .buttonStyle(.glass)
            }
            .padding(.top, 4)
        }
        .controlSize(.large)
        .padding(28)
        .frame(width: 440)
    }
}
