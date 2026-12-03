import AudioToolbox
import Foundation

final class AudioReader {
    static let sampleRate = 16_000
    let totalSamples: Double
    private let file: ExtAudioFileRef
    private let channels: Int

    init(_ url: URL) throws {
        var opened: ExtAudioFileRef?
        let status = ExtAudioFileOpenURL(url as CFURL, &opened)
        guard status == noErr, let opened else { throw DecodeError(status: status) }
        var source = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: source))
        let inspected = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileDataFormat, &size, &source)
        guard inspected == noErr else {
            ExtAudioFileDispose(opened)
            throw DecodeError(status: inspected)
        }
        var frames: Int64 = 0
        size = UInt32(MemoryLayout.size(ofValue: frames))
        let measured = ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
        guard measured == noErr, source.mSampleRate > 0, frames >= 0 else {
            ExtAudioFileDispose(opened)
            throw DecodeError(status: measured == noErr ? kAudioFileInvalidFileError : measured)
        }
        totalSamples = Double(frames) * Double(Self.sampleRate) / source.mSampleRate
        let stride = UInt32(MemoryLayout<Float>.size) * source.mChannelsPerFrame
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(Self.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: stride,
            mFramesPerPacket: 1, mBytesPerFrame: stride, mChannelsPerFrame: source.mChannelsPerFrame,
            mBitsPerChannel: 32, mReserved: 0
        )
        let configured = ExtAudioFileSetProperty(opened, kExtAudioFileProperty_ClientDataFormat,
                                                 UInt32(MemoryLayout.size(ofValue: format)), &format)
        guard configured == noErr else {
            ExtAudioFileDispose(opened)
            throw DecodeError(status: configured)
        }
        file = opened
        channels = Int(source.mChannelsPerFrame)
    }

    deinit { ExtAudioFileDispose(file) }

    func read(upTo limit: Int) throws -> [Float] {
        let block = min(16_384, limit)
        var interleaved = [Float](repeating: 0, count: block * channels)
        return try interleaved.withUnsafeMutableBufferPointer { pcm in
            try [Float](unsafeUninitializedCapacity: limit) { mono, count in
                while count < limit {
                    try Task.checkCancellation()
                    var frames = UInt32(min(block, limit - count))
                    var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels), mDataByteSize: frames * UInt32(channels * 4),
                        mData: pcm.baseAddress
                    ))
                    let status = ExtAudioFileRead(file, &frames, &list)
                    guard status == noErr else { throw DecodeError(status: status) }
                    if frames == 0 { break }
                    // Some lossless decoders select only channel zero if asked for mono directly.
                    for frame in 0..<Int(frames) {
                        var sum: Float = 0
                        for channel in 0..<channels { sum += pcm[frame * channels + channel] }
                        mono[count + frame] = sum / Float(channels)
                    }
                    count += Int(frames)
                }
            }
        }
    }
}

private struct DecodeError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        "macOS could not read this recording (Core Audio \(status)). Try an exported audio file, such as a Voice Memos .m4a."
    }
}
