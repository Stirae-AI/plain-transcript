import CryptoKit
import Foundation

public enum ModelProgress: Sendable {
    case downloading(Progress)
    case verifying
}

struct ModelAsset: Sendable {
    let remote: URL
    let bytes: Int64
    let sha256: String

    static let whisperSmall = ModelAsset(
        remote: URL(string: "https://github.com/Stirae-AI/stirae-model-artifacts/releases/download/whisper-80da2d8b/ggml-small.bin")!,
        bytes: 487_601_967,
        sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
    )

    func matches(_ file: URL) throws -> Bool {
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(exactly: bytes) else {
            return false
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == sha256
    }
}

private final class DownloadMeter: NSObject, URLSessionTaskDelegate {
    let report: @Sendable (ModelProgress) -> Void

    init(report: @escaping @Sendable (ModelProgress) -> Void) {
        self.report = report
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        report(.downloading(task.progress))
    }
}

public actor ModelStore {
    private let directory: URL
    private let asset: ModelAsset

    public init(directory: URL = URL.applicationSupportDirectory
        .appending(path: "Plain Transcript/Models", directoryHint: .isDirectory)) {
        self.init(directory: directory, asset: .whisperSmall)
    }

    init(directory: URL, asset: ModelAsset) {
        self.directory = directory
        self.asset = asset
    }

    private var destination: URL { directory.appending(component: asset.remote.lastPathComponent) }

    public func installedModel() throws -> URL? {
        guard FileManager.default.fileExists(atPath: destination.path), try asset.matches(destination) else { return nil }
        return destination
    }

    public func download(report: @escaping @Sendable (ModelProgress) -> Void) async throws -> URL {
        if let installed = try installedModel() { return installed }
        let session = URLSession(configuration: .ephemeral, delegate: DownloadMeter(report: report), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (download, response) = try await session.download(from: asset.remote)
        defer { try? FileManager.default.removeItem(at: download) }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else {
            throw ModelError.response(http.statusCode)
        }
        report(.verifying)
        return try install(download)
    }

    func install(_ download: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appending(component: ".\(UUID().uuidString).partial")
        try fm.moveItem(at: download, to: staging)
        defer { try? fm.removeItem(at: staging) }
        guard try asset.matches(staging) else { throw ModelError.invalidDownload }
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
        return destination
    }
}

private enum ModelError: LocalizedError {
    case invalidDownload
    case response(Int)

    var errorDescription: String? {
        switch self {
        case .invalidDownload: "The model download did not match its published checksum. Please retry setup."
        case .response(let status): "The model server returned HTTP \(status). Please retry setup."
        }
    }
}
