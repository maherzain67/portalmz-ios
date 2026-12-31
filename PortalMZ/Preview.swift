import AVFoundation
import SwiftUI

/// Shows the camera's pictures as they come in, upright.
final class Preview {
    let layer = AVSampleBufferDisplayLayer()

    func show(_ image: CVPixelBuffer, at time: TimeInterval) {
        if layer.status == .failed { layer.flush() }
        guard layer.isReadyForMoreMediaData else { return }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 90_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(list) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(list, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        layer.enqueue(sample)
    }
}

struct PreviewView: UIViewRepresentable {
    let preview: Preview

    func makeUIView(context: Context) -> Holder { Holder(preview.layer) }
    func updateUIView(_ view: Holder, context: Context) {}

    final class Holder: UIView {
        private let picture: AVSampleBufferDisplayLayer
        init(_ picture: AVSampleBufferDisplayLayer) {
            self.picture = picture
            super.init(frame: .zero)
            clipsToBounds = true
            picture.videoGravity = .resizeAspectFill
            layer.addSublayer(picture)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // the camera's pictures lie on their side when the phone is upright
            picture.bounds = CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
            picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
            picture.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
            CATransaction.commit()
        }
    }
}
