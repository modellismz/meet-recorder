"""Exercise the production AudioSink and mixer against synthetic device PCM.

Main.swift up to `final class Recorder:` is pure capture and mix code, so it compiles on its own
and the harness below drives it. The rates and channel counts cover what Bluetooth headsets and
system capture actually produce, which is where the mixer used to get the offsets wrong.
"""
from pathlib import Path
import subprocess
import tempfile
import unittest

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
FRAMEWORKS = ['Cocoa', 'AVFoundation', 'ScreenCaptureKit', 'CoreMedia']


class CaptureAndMix(unittest.TestCase):
    output = ''

    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.TemporaryDirectory(prefix='meet-audio-formats-')
        test_dir = Path(cls.dir.name)
        swift, binary = test_dir / 'main.swift', test_dir / 'test-audio-formats'
        swift.write_text(source + harness)
        compile = subprocess.run(['xcrun', 'swiftc', str(swift), '-o', str(binary)]
                                 + sum([['-framework', f] for f in FRAMEWORKS], []),
                                 capture_output=True, text=True, timeout=600)
        if compile.returncode:
            cls.output = ''
            cls.failure = f'the capture harness did not compile\n{compile.stderr[-2000:]}'
            return
        run = subprocess.run([str(binary), str(test_dir)], capture_output=True, text=True, timeout=600)
        cls.output = run.stdout + run.stderr
        cls.failure = None if run.returncode == 0 else f'harness exit {run.returncode}\n{cls.output[-2000:]}'

    @classmethod
    def tearDownClass(cls):
        cls.dir.cleanup()

    def setUp(self):
        if self.failure:
            self.fail(self.failure)

    def test_the_sink_writes_decodable_audio_at_every_device_rate(self):
        for rate in (8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000):
            for channels in (1, 2):
                self.assertIn(f'PASS decode {rate} Hz, {channels} channels', self.output,
                              f'{rate} Hz {channels} channel capture is missing from the run')

    def test_the_mix_lines_up_a_bluetooth_mic_with_stereo_system_audio(self):
        self.assertIn('PASS mixed 16 kHz mono microphone + 48 kHz stereo system', self.output,
                      'the microphone offset or the 48 kHz mono output regressed')


if __name__ == '__main__':
    unittest.main()
