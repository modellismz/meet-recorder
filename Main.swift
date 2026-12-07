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
            // Bluetooth call microphones may deliver 8/16 kHz. Their AAC encoder
            // rejects the 64 kbps mono target used for a 48 kHz built-in mic.
            let targetBitRate = format.channelCount == 1 ? 64000 : 96000
            let bitRate = min(targetBitRate, Int(format.sampleRate) * Int(format.channelCount) * 2)
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                                          AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: bitRate]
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

func exportMix(_ sources: [(URL, Double)], to output: URL, microphoneBoostDB: Float = 0) async throws {
    let composition = AVMutableComposition()
    let mix = AVMutableAudioMix()
    var parameters: [AVMutableAudioMixInputParameters] = []
    for (url, offset) in sources {
        let asset = AVURLAsset(url: url)
        guard let source = try await asset.loadTracks(withMediaType: .audio).first,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, CMTimeGetSeconds(duration) > 0 else { continue }
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: CMTime(seconds: max(0, offset), preferredTimescale: 48000))
        let volume = AVMutableAudioMixInputParameters(track: track)
        let ratio = pow(Float(10), microphoneBoostDB / 20)
        let hasMic = sources.contains { $0.0.lastPathComponent == "microphone.caf" }
        let gain: Float = sources.count == 1 ? 1 : hasMic ? (url.lastPathComponent == "microphone.caf" ? ratio / (1 + ratio) : 1 / (1 + ratio)) : 1 / Float(sources.count)
        volume.setVolume(gain, at: .zero)
        parameters.append(volume)
    }
    guard !parameters.isEmpty else { throw RecorderError.message("No audio was received. Check recording permissions and try again.") }
    mix.inputParameters = parameters
    let tracks = try await composition.loadTracks(withMediaType: .audio)
    let reader = try AVAssetReader(asset: composition)
    let read = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32])
    read.audioMix = mix
    reader.add(read)
    let writer = try AVAssetWriter(outputURL: output, fileType: .m4a)
    let write = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
    writer.add(write)
    guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? RecorderError.message("Cannot start audio export.") }
    writer.startSession(atSourceTime: .zero)
    while reader.status == .reading {
        if !write.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000); continue }
        guard let sample = read.copyNextSampleBuffer() else { break }
        guard write.append(sample) else { reader.cancelReading(); throw writer.error ?? RecorderError.message("Cannot write audio.") }
    }
    guard reader.status == .completed else { writer.cancelWriting(); throw reader.error ?? RecorderError.message("Audio export interrupted.") }
    write.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? RecorderError.message("Audio export failed.") }
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "local.meetrecorder.audio")
    var stream: SCStream?
    var system: AudioSink?
    var microphone: AudioSink?
    var folder: URL?
    var callback: ((String) -> Void)?
    var failed = false
    var microphoneBoostDB: Float = 6

    var onPCM: ((AVAudioPCMBuffer, String) -> Void)?
    func start(includeMic: Bool) async throws {
        try FileManager.default.createDirectory(at: recordingsRoot, withIntermediateDirectories: true)
        if let space = try recordingsRoot.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity, space < 256_000_000 {
            throw RecorderError.message("Less than 256 MB of storage remains. Free some space before recording.")
        }
        if includeMic {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard allowed else { throw RecorderError.message("Allow Microphone for Meet Recorder in System Settings → Privacy & Security → Microphone, then try again.") }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw RecorderError.message("No display found.") }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let directory = recordingsRoot.appendingPathComponent("Meeting-\(stamp)-\(UUID().uuidString.prefix(4))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        folder = directory
        system = AudioSink(directory.appendingPathComponent("system.caf"))
        microphone = includeMic ? AudioSink(directory.appendingPathComponent("microphone.caf")) : nil
        system?.onPCM = { [weak self] pcm in self?.onPCM?(pcm, "System") }
        microphone?.onPCM = { [weak self] pcm in self?.onPCM?(pcm, "You") }
        failed = false
        let configuration = SCStreamConfiguration()
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 1)
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48000
        configuration.channelCount = 2
        configuration.captureMicrophone = includeMic
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let capture = SCStream(filter: filter, configuration: configuration, delegate: self)
        try capture.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        if includeMic { try capture.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
        stream = capture
        do { try await capture.startCapture() }
        catch { stream = nil; throw error }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard !failed else { return }
        do {
            if outputType == .audio { try system?.append(sampleBuffer) }
            if outputType == .microphone { try microphone?.append(sampleBuffer) }
        } catch {
            failed = true
            DispatchQueue.main.async { self.callback?(error.localizedDescription) }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.callback?(error.localizedDescription) }
    }
    func levels() -> (Float, Float, Bool, Bool) {
        queue.sync { (system?.peak ?? 0, microphone?.peak ?? 0, (system?.frames ?? 0) > 0, (microphone?.frames ?? 0) > 0) }
    }
    func stop() async throws -> URL {
        var stopError: Error?
        if let stream { do { try await stream.stopCapture() } catch { stopError = error } }
        stream = nil
        let sources: [(URL, Double)] = queue.sync {
            let sinks = [system, microphone].compactMap { $0 }
            sinks.forEach { $0.close() }
            let populated = sinks.filter { $0.origin != nil && $0.frames > 0 }
            let earliest = populated.compactMap { $0.origin.map(CMTimeGetSeconds) }.min() ?? 0
            return populated.map { ($0.url, max(0, CMTimeGetSeconds($0.origin!) - earliest)) }
        }
        guard let folder else { throw stopError ?? RecorderError.message("Recording did not start.") }
        let metadata: [String: Any] = ["version": 2, "source_codec": "AAC", "microphone_mix_boost_db": microphoneBoostDB,
            "sources": sources.map { ["file": $0.0.lastPathComponent, "offset_seconds": $0.1] as [String: Any] }]
        if let data = try? JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted]) {
            try? data.write(to: folder.appendingPathComponent("recording.json"), options: .atomic)
        }
        let output = folder.appendingPathComponent("meeting.m4a")
        try await exportMix(sources, to: output, microphoneBoostDB: microphoneBoostDB)
        return output
    }
}

if CommandLine.arguments.contains("--format-self-test") {
    do { try formattingSelfTest(); exit(0) } catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--enable-login") {
    do { try StartupService.enable(); print("Open at login: " + StartupService.status + "; quiet menu-bar startup at login: " + String(StartupService.startsQuietlyAtLogin)); exit(StartupService.isEnabled ? 0 : 2) }
    catch { fputs("Login registration failed: \(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--login-status") {
    print("Open at login: " + StartupService.status + "; quiet menu-bar startup at login: " + String(StartupService.startsQuietlyAtLogin)); exit(0)
} else if CommandLine.arguments.contains("--configure-credentials") {
    do {
        let values = try JSONDecoder().decode([String: String].self, from: FileHandle.standardInput.readDataToEndOfFile())
        for (account, value) in values where ["OpenAI", "Gateway"].contains(account) { try Secrets.save(value, account: account) }
        print("Credentials saved in Keychain."); exit(0)
    } catch { fputs("Keychain setup failed: \(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--test-providers"), let last = CommandLine.arguments.last {
    Task {
        do { try await providerIntegrationTest(URL(fileURLWithPath: last)); exit(0) }
        catch { fputs("FAIL: \(error.localizedDescription)\n", stderr); exit(1) }
    }; RunLoop.main.run()
} else if CommandLine.arguments.contains("--notification-status") {
    Task {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        print("Notification authorization: \(settings.authorizationStatus.rawValue), alerts: \(settings.alertSetting.rawValue)"); exit(0)
    }; RunLoop.main.run()
} else if CommandLine.arguments.contains("--detection-self-test") {
    let match = MeetingDetector.candidate(bundle: "company.thebrowser.dia", title: "Meet - abc-defg-hij", microphoneActive: false)
    let miss = MeetingDetector.candidate(bundle: "company.thebrowser.dia", title: "Meet Recorder documentation", microphoneActive: true)
    let teams = MeetingDetector.candidate(bundle: "com.microsoft.teams2", title: "Project sync", microphoneActive: true)
    guard match?.name == "Google Meet", miss == nil, teams?.name == "Microsoft Teams" else { fputs("FAIL: meeting classification\n", stderr); exit(1) }
    print("PASS: muted Meet window, active Teams call, ordinary browser page ignored"); exit(0)
} else if CommandLine.arguments.contains("--api-probe") {
    Task {
        do {
            for provider in [Provider.gateway, .openai] {
                let models = try await APIClient.shared.models(provider)
                UserDefaults.standard.set(models, forKey: "models." + provider.account)
                print(provider.rawValue + ": " + models.joined(separator: ", "))
            }
            UserDefaults.standard.synchronize()  // exit() would otherwise drop the cached model list
            exit(0)
        } catch { fputs("API probe failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }; RunLoop.main.run()
} else if CommandLine.arguments.contains("--ui-self-test") {
    do { try workspaceSelfTest(); exit(0) } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--notes-self-test") {
    do { try notesSelfTest(); exit(0) } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--import-idempotence-self-test") {
    do { try importIdempotenceSelfTest(); exit(0) } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
} else if let index = CommandLine.arguments.firstIndex(of: "--speech-fold"), CommandLine.arguments.count > index + 1 {
    // Publishes the app's comparison rule so the Python score harness can prove it matches, rather
    // than re-implementing it in Python and agreeing with itself.
    print(MeetingQnA.speech(CommandLine.arguments[index + 1])); exit(0)
} else if CommandLine.arguments.contains("--ask-self-test") {
    do { try askSelfTest(); exit(0) } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--config-summary") {
    FileHandle.standardOutput.write(Endpoints.summary(defaults: UserDefaults.standard)); exit(0)
} else if CommandLine.arguments.contains("--action-board-self-test") {
    do { try actionBoardSelfTest(); exit(0) } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
} else if let index = CommandLine.arguments.firstIndex(of: "--action-board"), CommandLine.arguments.count > index + 1 {
    do { try actionBoardDump(notesDir: URL(fileURLWithPath: CommandLine.arguments[index + 1])); exit(0) }
    catch { fputs("Action board failed: \(error.localizedDescription)\n", stderr); exit(1) }
} else if CommandLine.arguments.contains("--self-test") {
    Task {
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meet-recorder-test-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var sources: [(URL, Double)] = []
            for channel in 0..<2 {
                let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: UInt32(channel + 1))!
                let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
                pcm.frameLength = 48000
                for c in 0..<Int(format.channelCount) {
                    for frame in 0..<48000 { pcm.floatChannelData![c][frame] = 0.1 * sin(Float(frame) * Float(channel == 0 ? 440 : 660) * 2 * .pi / 48000) }
                }
                let url = folder.appendingPathComponent("source-\(channel).caf")
                let sink = AudioSink(url)
                try sink.write(pcm, timestamp: .zero)
                sink.close()
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size < 100_000 else { throw RecorderError.message("Source was not compressed") }
                sources.append((url, Double(channel) * 0.5))
            }
            let output = folder.appendingPathComponent("mix.m4a")
            try await exportMix(sources, to: output)
            let duration = try await AVURLAsset(url: output).load(.duration)
            guard abs(CMTimeGetSeconds(duration) - 1.5) < 0.1 else { throw RecorderError.message("Wrong mixed duration") }
            let verify = try AVAudioFile(forReading: output)
            guard verify.processingFormat.channelCount == 1 else { throw RecorderError.message("Expected mono voice export") }
            print("PASS: mono/stereo compressed sources, two-source M4A mix, timestamp offset, duration \(CMTimeGetSeconds(duration))s. \(output.path)")
            exit(0)
        } catch { fputs("FAIL: \(error)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
}
