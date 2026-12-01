import Cocoa
import AVFoundation
import ScreenCaptureKit
import CoreMedia

let recordingsRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Meet Recordings", isDirectory: true)

enum RecorderError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

// Compressed source tracks are kept separately for recovery and remixes.
final class AudioSink {
    let url: URL
    var file: AVAudioFile?
    var origin: CMTime?
    var frames: AVAudioFramePosition = 0
    var peak: Float = 0
    var onPCM: ((AVAudioPCMBuffer) -> Void)?
    init(_ url: URL) { self.url = url }

    func append(_ sample: CMSampleBuffer) throws {
        guard sample.isValid, CMSampleBufferGetNumSamples(sample) > 0,
              let description = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let format = AVAudioFormat(streamDescription: asbd),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))) else { return }
        pcm.frameLength = pcm.frameCapacity
        let result = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(pcm.frameLength), into: pcm.mutableAudioBufferList)
        guard result == noErr else { throw RecorderError.message("Audio conversion failed: \(result)") }
        try write(pcm, timestamp: CMSampleBufferGetPresentationTimeStamp(sample))
        onPCM?(pcm)
    }

    func write(_ pcm: AVAudioPCMBuffer, timestamp: CMTime) throws {
        let format = pcm.format
        if file == nil {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                                          AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: Int(CommandLine.arguments.count > 4 ? CommandLine.arguments[4] : "64000")!]
            file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            origin = timestamp
        }
        guard let file else { return }
        guard file.processingFormat == format else { throw RecorderError.message("Audio device format changed. Stop and start a new recording.") }
        // Preserve pauses in a source so the two voices remain aligned.
        let target = AVAudioFramePosition(max(0, CMTimeGetSeconds(CMTimeSubtract(timestamp, origin!))) * format.sampleRate)
        if target > frames + 64 {
            var gap = target - frames
            guard gap < AVAudioFramePosition(format.sampleRate * 600) else { throw RecorderError.message("Audio clock jumped. Start a new recording.") }
            while gap > 0 {
                let count = AVAudioFrameCount(min(gap, 8192))
                let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
                silence.frameLength = count
                for buffer in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
                    if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                }
                try file.write(from: silence)
                gap -= AVAudioFramePosition(count)
                frames += AVAudioFramePosition(count)
            }
        }
        try file.write(from: pcm)
        frames += AVAudioFramePosition(pcm.frameLength)
        if let channels = pcm.floatChannelData {
            var level: Float = 0
            let count = Int(pcm.frameLength) * (format.isInterleaved ? Int(format.channelCount) : 1)
            for index in stride(from: 0, to: count, by: 8) { level = max(level, abs(channels[0][index])) }
            peak = level
        }
    }
    func close() { file = nil }
}

let rate = Double(CommandLine.arguments[1])!
let count = UInt32(CommandLine.arguments[2])!
let url = URL(fileURLWithPath: CommandLine.arguments[3])
let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: count)!
let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate))!
pcm.frameLength = pcm.frameCapacity
for c in 0..<Int(count) {
    for i in 0..<Int(pcm.frameLength) { pcm.floatChannelData![c][i] = 0.1 * sin(Float(i) * 440 * 2 * .pi / Float(rate)) }
}
do {
    let sink = AudioSink(url)
    try sink.write(pcm, timestamp: .zero)
    sink.close()
    print("PASS rate=\(rate) channels=\(count) frames=\(sink.frames)")
} catch { print("FAIL rate=\(rate) channels=\(count) error=\(error as NSError)"); exit(1) }
