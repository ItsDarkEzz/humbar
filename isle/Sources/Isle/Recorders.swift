import AVFoundation
import ScreenCaptureKit

@MainActor
final class ScreenRecorder: NSObject, SCRecordingOutputDelegate {
    static let shared = ScreenRecorder()
    private var stream: SCStream?

    func toggle(model: IslandModel) {
        if model.screenRecordingSince != nil { stop(model: model) } else { start(model: model) }
    }

    private func start(model: IslandModel) {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            model.note("Разрешите Isle запись экрана в Системных настройках")
            return
        }
        Task { @MainActor in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else { return }
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let config = SCStreamConfiguration()
                let scale = Int(NSScreen.main?.backingScaleFactor ?? 2)
                config.width = display.width * scale
                config.height = display.height * scale
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.showsCursor = true
                let output = SCRecordingOutputConfiguration()
                output.outputURL = Shelf.directory.appendingPathComponent("Запись экрана \(Shelf.stamp()).mov")
                output.outputFileType = .mov
                let recording = SCRecordingOutput(configuration: output, delegate: self)
                let stream = SCStream(filter: filter, configuration: config, delegate: nil)
                try stream.addRecordingOutput(recording)
                try await stream.startCapture()
                self.stream = stream
                model.screenRecordingSince = Date()
            } catch {
                Log.write("screen recording failed: \(error)")
                model.note("Не удалось начать запись экрана")
            }
        }
    }

    private func stop(model: IslandModel) {
        let stream = self.stream
        self.stream = nil
        model.screenRecordingSince = nil
        Task { @MainActor in
            try? await stream?.stopCapture()
            try? await Task.sleep(for: .milliseconds(600))
            model.reloadShelf()
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Log.write("screen recording output failed: \(error)")
    }
}

@MainActor
final class VoiceRecorder {
    static let shared = VoiceRecorder()
    static let bars = 28
    private var recorder: AVAudioRecorder?
    private var meter: Timer?

    func toggle(model: IslandModel) {
        if recorder != nil { stop(model: model) } else { start(model: model) }
    }

    private func start(model: IslandModel) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard granted else { return model.note("Разрешите Isle доступ к микрофону в Системных настройках") }
                    self.begin(model: model)
                }
            }
        }
    }

    private func begin(model: IslandModel) {
        let url = Shelf.directory.appendingPathComponent("Диктофон \(Shelf.stamp()).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else {
            return model.note("Не удалось начать запись голоса")
        }
        recorder.isMeteringEnabled = true
        recorder.record()
        self.recorder = recorder
        model.voiceLevels = Array(repeating: 0, count: Self.bars)
        model.voiceSince = Date()
        meter = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak model] _ in
            MainActor.assumeIsolated {
                guard let model else { return }
                recorder.updateMeters()
                let level = max(0, min(1, (recorder.averagePower(forChannel: 0) + 50) / 50))
                model.voiceLevels = Array(model.voiceLevels.dropFirst()) + [level]
            }
        }
    }

    private func stop(model: IslandModel) {
        recorder?.stop()
        recorder = nil
        meter?.invalidate()
        meter = nil
        model.voiceSince = nil
        model.reloadShelf()
    }
}
