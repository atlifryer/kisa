import AppKit
import AVFoundation
import ScreenCaptureKit

/// Records a screen region to a .mov using SCStream + SCRecordingOutput.
@MainActor
final class ScreenRecorder: NSObject {
    static let shared = ScreenRecorder()

    private(set) var isRecording = false
    private(set) var startDate: Date?
    var onStateChange: (() -> Void)?

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var outputURL: URL?
    private var border: RegionBorderWindow?
    private var clicks: ClickOverlay?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private let sampleQueue = DispatchQueue(label: "kisa.recorder.samples")
    private let sink = FrameSink()

    func start(screen: NSScreen, localRect: CGRect) async throws {
        guard !isRecording else { return }
        let isFull = localRect.size == screen.frame.size

        // The click overlay must be on screen before we list windows, so the filter can let it in.
        var clicks: ClickOverlay?
        if Prefs.showClicks {
            let overlay = ClickOverlay(globalRect: screen.globalRect(fromLocal: localRect), screen: screen)
            overlay.start()
            clicks = overlay
        }
        var started = false
        defer { if !started { clicks?.stop() } }   // don't leave the overlay up if starting fails
        var content = try await ScreenCapture.content()
        if let overlay = clicks {
            // The window server can take a moment to list a window that was just ordered in.
            var tries = 0
            while !content.windows.contains(where: { $0.windowID == CGWindowID(overlay.window.windowNumber) }), tries < 10 {
                try? await Task.sleep(for: .milliseconds(50))
                content = try await ScreenCapture.content()
                tries += 1
            }
        }
        let filter = try ScreenCapture.filter(for: screen, in: content, showing: clicks.map { [$0.window] } ?? [])

        let cfg = ScreenCapture.configuration(for: screen, localRect: isFull ? nil : localRect, showsCursor: true)
        // Encoders want even dimensions.
        cfg.width -= cfg.width % 2
        cfg.height -= cfg.height % 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        cfg.queueDepth = 6

        let url = Output.uniqueURL(Prefs.saveDirectory.appendingPathComponent(Output.filename("Recording", ext: "mov")))
        let rc = SCRecordingOutputConfiguration()
        rc.outputURL = url
        rc.outputFileType = .mov
        // H.264 tops out around 4K; use HEVC for larger (e.g. 5K Retina) captures.
        rc.videoCodecType = (cfg.width > 4096 || cfg.height > 2304) ? .hevc : .h264

        let stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        // A plain screen output keeps the stream pumping frames to the recording output.
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sampleQueue)
        let output = SCRecordingOutput(configuration: rc, delegate: self)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        started = true

        self.stream = stream
        self.recordingOutput = output
        self.outputURL = url
        self.isRecording = true
        self.startDate = Date()
        self.clicks = clicks

        if !isFull {
            let b = RegionBorderWindow(globalRect: screen.globalRect(fromLocal: localRect), color: .systemRed, dashed: true)
            b.orderFrontRegardless()
            border = b
        }
        onStateChange?()
    }

    func stop() async {
        guard isRecording, let stream else { return }
        isRecording = false
        border?.orderOut(nil)
        border = nil
        clicks?.stop()
        clicks = nil
        onStateChange?()

        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            finishContinuation = c
            Task { @MainActor in
                do { try await stream.stopCapture() } catch { NSLog("Kisa: stopCapture \(error)") }
                // Fallback in case the finish callback never arrives.
                try? await Task.sleep(for: .seconds(3))
                self.resumeFinish()
            }
        }

        self.stream = nil
        self.recordingOutput = nil
        self.startDate = nil
        if let url = outputURL, FileManager.default.fileExists(atPath: url.path) {
            QuickAccessManager.shared.show(.video(url))
            HistoryStore.shared.addRecording(url)
        }
        outputURL = nil
    }

    fileprivate func resumeFinish() {
        finishContinuation?.resume()
        finishContinuation = nil
    }
}

extension ScreenRecorder: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in
            NSLog("Kisa: stream stopped \(error)")
            if self.isRecording { await self.stop() }
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.resumeFinish() }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        Task { @MainActor in
            NSLog("Kisa: recording failed \(error)")
            self.resumeFinish()
        }
    }
}

private final class FrameSink: NSObject, SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}
}
