import AVFoundation
import Photos

/// Writes the camera's pictures to a video and puts it in Photos.
/// Used from the tracker's work queue only.
final class Recorder {
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var angle: CGFloat = 0
    private var wanted = false
    private var written = 0, skipped = 0, first: TimeInterval = 0, last: TimeInterval = 0

    var isOn: Bool { wanted }
    #if targetEnvironment(simulator)
    var spent: [Double] = [] // seconds of work on each picture, for the build check
    #endif

    /// angle: how far the picture must be turned to be upright
    func start(angle: CGFloat) {
        self.angle = angle
        written = 0; skipped = 0
        #if targetEnvironment(simulator)
        spent = []
        #endif
        wanted = true
    }

    func add(_ image: CVPixelBuffer, at time: TimeInterval) {
        guard wanted else { return }
        let stamp = CMTime(seconds: time, preferredTimescale: 90_000)
        if writer == nil {
            first = time
            do { try open(image, stamp) } catch { wanted = false; return }
        }
        last = time
        if writer?.status == .writing, input?.isReadyForMoreMediaData == true,
           adaptor?.append(image, withPresentationTime: stamp) == true {
            written += 1
        } else {
            skipped += 1 // the encoder is still busy
        }
    }

    private func open(_ image: CVPixelBuffer, _ stamp: CMTime) throws {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let w = try AVAssetWriter(outputURL: folder.appendingPathComponent("Portal \(name.string(from: Date())).mp4"), fileType: .mp4)
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: CVPixelBufferGetWidth(image),
            AVVideoHeightKey: CVPixelBufferGetHeight(image),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 30_000_000, AVVideoExpectedSourceFrameRateKey: 60],
        ])
        i.expectsMediaDataInRealTime = true
        i.transform = CGAffineTransform(rotationAngle: angle)
        w.add(i)
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
        guard w.startWriting() else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        w.startSession(atSourceTime: stamp)
        writer = w; input = i; adaptor = a
    }

    /// Finishes the video and calls back with what to tell the person.
    func stop(_ done: @escaping (String) -> Void) {
        wanted = false
        guard let w = writer else { done("The recording could not start."); return }
        writer = nil
        input?.markAsFinished()
        input = nil; adaptor = nil
        guard w.status == .writing else {
            done("The recording failed: \(w.error?.localizedDescription ?? "unknown problem")")
            return
        }
        let rate = Int((Double(written) / max(0.1, last - first)).rounded())
        #if targetEnvironment(simulator)
        let offered = Double(written + skipped) / max(0.1, last - first)
        let t = spent.sorted(), ms = { (part: Double) in t.isEmpty ? 0 : Int(t[Int(Double(t.count - 1) * part)] * 1000) }
        try? "written \(written) skipped \(skipped) offered \(Int(offered)) a second, work per picture \(ms(0.5)) ms, slowest \(ms(1)) ms"
            .write(to: w.outputURL.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        #endif
        w.finishWriting {
            guard w.status == .completed else {
                done("The recording failed: \(w.error?.localizedDescription ?? "unknown problem")")
                return
            }
            let kept = "Kept in the Files app, under PortalMZ."
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else { done(kept); return }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: w.outputURL)
                }) { ok, _ in
                    #if !targetEnvironment(simulator) // the build check looks at the file
                    if ok { try? FileManager.default.removeItem(at: w.outputURL) }
                    #endif
                    done(ok ? "Saved to Photos, \(rate) frames a second." : kept)
                }
            }
        }
    }
}
