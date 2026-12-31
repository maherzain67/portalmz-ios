import ARKit
import SwiftUI

/// Finds your eyes with the Face ID camera and passes them to the PC.
final class Tracker: NSObject, ObservableObject, ARSessionDelegate {
    @Published var pc: PC? {
        didSet {
            UserDefaults.standard.set(pc?.url, forKey: "link")
            connected = false
            wrongCode = false
            link.open(pc)
        }
    }
    @Published private(set) var connected = false
    @Published private(set) var wrongCode = false
    @Published private(set) var distance: Float?      // phone to eyes, metres
    @Published private(set) var spot = CGPoint(x: 0.5, y: 0.5) // where your face is in the camera view
    @Published private(set) var problem: String?

    private let session = ARSession()
    private let link = Link()
    private let work = DispatchQueue(label: "eyes", qos: .userInteractive)
    private var lastShown: TimeInterval = 0
    private var lastReply = Date.distantPast
    private var clock: Timer?

    override init() {
        super.init()
        session.delegate = self
        session.delegateQueue = work
        link.onReply = { [weak self] reply in
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastReply = Date()
                let good = reply == .ok
                if self.connected != good { self.connected = good }
                if self.wrongCode == good { self.wrongCode = !good }
            }
        }
        if let text = UserDefaults.standard.string(forKey: "link"), let url = URL(string: text), let saved = PC(url: url) {
            pc = saved
            link.open(saved) // didSet does not run inside init
        }
    }

    func start() {
        UIApplication.shared.isIdleTimerDisabled = true
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.connected, Date().timeIntervalSince(self.lastReply) > 2.5 { self.connected = false }
        }
        link.open(pc)
        #if targetEnvironment(simulator)
        pretend()
        #else
        guard ARFaceTrackingConfiguration.isSupported else {
            problem = "This iPhone has no Face ID camera, which PortalMZ needs."
            return
        }
        problem = nil
        let setup = ARFaceTrackingConfiguration()
        setup.worldAlignment = .gravity // keeps "up" really up, however the phone leans
        setup.maximumNumberOfTrackedFaces = 1
        setup.isLightEstimationEnabled = false
        if let fast = ARFaceTrackingConfiguration.supportedVideoFormats
            .filter({ $0.framesPerSecond >= 60 })
            .min(by: { $0.imageResolution.width < $1.imageResolution.width }) {
            setup.videoFormat = fast
        }
        session.run(setup, options: [.resetTracking, .removeExistingAnchors])
        #endif
    }

    func stop() {
        UIApplication.shared.isIdleTimerDisabled = false
        clock?.invalidate()
        session.pause()
        link.open(nil)
        connected = false
        distance = nil
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard let face = frame.anchors.lazy.compactMap({ $0 as? ARFaceAnchor }).first(where: { $0.isTracked }) else {
            link.send(nil)
            show(nil, .zero, frame.timestamp)
            return
        }
        let left = place(face.transform * face.leftEyeTransform)
        let right = place(face.transform * face.rightEyeTransform)
        link.send((left, right))
        let middle = (left + right) / 2
        let at = frame.camera.projectPoint(middle, orientation: .portrait, viewportSize: CGSize(width: 1, height: 1))
        show(simd_distance(middle, place(frame.camera.transform)), at, frame.timestamp)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        let denied = (error as? ARError)?.code == .cameraUnauthorized
        DispatchQueue.main.async {
            self.distance = nil
            self.problem = denied
                ? "PortalMZ may not use the camera. Turn it on in Settings > Apps > PortalMZ."
                : "Tracking stopped: \(error.localizedDescription)"
        }
    }

    func sessionInterruptionEnded(_ session: ARSession) {
        DispatchQueue.main.async { self.start() }
    }

    private func place(_ m: simd_float4x4) -> SIMD3<Float> {
        SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }

    /// The screen only needs a few updates a second; the PC gets every one.
    private func show(_ d: Float?, _ at: CGPoint, _ time: TimeInterval) {
        guard time - lastShown > 0.1 else { return }
        lastShown = time
        DispatchQueue.main.async {
            self.distance = d
            if d != nil { self.spot = at }
        }
    }

    #if targetEnvironment(simulator)
    private var pretender: Timer?
    /// The simulator has no camera, so the build check uses a made-up viewer.
    private func pretend() {
        pretender?.invalidate()
        pretender = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            let t = ProcessInfo.processInfo.systemUptime
            let x = Float(sin(t)) * 0.3
            self.link.send((SIMD3(x + 0.032, 0.4, 1.8), SIMD3(x - 0.032, 0.4, 1.8)))
            self.show(1.84, CGPoint(x: 0.5 + Double(x), y: 0.4), t)
        }
    }
    #endif
}
