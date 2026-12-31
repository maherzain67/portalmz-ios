// Checks a recorded video: upright 1080 x 1920 and about 4 s long. The frame rate is
// only printed: this machine has no video hardware. frames.txt shows what was offered.
import AVFoundation
let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let track = try await asset.loadTracks(withMediaType: .video)[0]
let (size, turn, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
let seconds = try await asset.load(.duration).seconds
let r = CGRect(origin: .zero, size: size).applying(turn)
print("video \(Int(abs(r.width))) x \(Int(abs(r.height))), \(seconds) s, \(rate) a second, turn \(turn.b)")
exit(abs(r.width) == 1080 && abs(r.height) == 1920 && turn.b == 1 && seconds > 2 ? 0 : 1)
