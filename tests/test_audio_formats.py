"""Exercise the production AudioSink and mixer with synthetic Bluetooth/device PCM."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Main.swift").read_text().split("final class Recorder:", 1)[0]
harness = r'''
Task {
    do {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        var mic: URL?
        var system: URL?
        for rate in [8000.0, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000] {
            for channels: AVAudioChannelCount in [1, 2] {
                let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
                let count = AVAudioFrameCount(rate / 10)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!
                buffer.frameLength = count
                for c in 0..<Int(channels) {
                    for i in 0..<Int(count) { buffer.floatChannelData![c][i] = 0.1 * sin(Float(i) * 440 * 2 * .pi / Float(rate)) }
                }
                let url = folder.appendingPathComponent("\(Int(rate))-\(channels).caf")
                let sink = AudioSink(url)
                for index in 0..<20 {
                    try sink.write(buffer, timestamp: CMTime(value: Int64(index) * Int64(count), timescale: Int32(rate)))
                }
                sink.close()
                let file = try AVAudioFile(forReading: url)
                let decoded = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
                try file.read(into: decoded)
                guard decoded.frameLength > 0,
                      abs(Double(decoded.frameLength) / rate - 2) < 0.1,
                      file.processingFormat.channelCount == channels,
                      decoded.floatChannelData.map({ abs($0[0][min(10, Int(decoded.frameLength) - 1)]) > 0.001 }) == true
                else { throw RecorderError.message("Source failed decode/duration/channel/signal check: \(url.lastPathComponent)") }
                print("PASS decode \(Int(rate)) Hz, \(channels) channels, \(decoded.frameLength) frames")
                if rate == 16000 && channels == 1 { mic = url }
                if rate == 48000 && channels == 2 { system = url }
            }
        }
        let output = folder.appendingPathComponent("bluetooth-system-mix.m4a")
        try await exportMix([(system!, 0), (mic!, 0.25)], to: output, microphoneBoostDB: 6)
        let duration = CMTimeGetSeconds(try await AVURLAsset(url: output).load(.duration))
        let file = try AVAudioFile(forReading: output)
        let pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: pcm)
        guard abs(duration - 2.25) < 0.1, file.processingFormat.channelCount == 1,
              file.processingFormat.sampleRate == 48000, pcm.frameLength > 0
        else { throw RecorderError.message("Bluetooth/system mix failed decode/offset/duration check") }
        print("PASS mixed 16 kHz mono microphone + 48 kHz stereo system: \(duration)s, 48 kHz mono M4A")
        exit(0)
    } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
}
RunLoop.main.run()
'''
with tempfile.TemporaryDirectory(prefix="meet-audio-formats-") as tmp:
    test_dir = Path(tmp)
    swift = test_dir / "main.swift"
    binary = test_dir / "test-audio-formats"
    swift.write_text(source + harness)
    subprocess.run(["xcrun", "swiftc", str(swift), "-o", str(binary), "-framework", "Cocoa",
                    "-framework", "AVFoundation", "-framework", "ScreenCaptureKit", "-framework", "CoreMedia"], check=True)
    subprocess.run([str(binary), str(test_dir)], check=True)
