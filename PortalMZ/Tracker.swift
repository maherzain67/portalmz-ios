import ARKit
import SwiftUI

enum Mode: String, CaseIterable {
    case film, eyes
    var name: String { self == .film ? "Filming" : "Eyes" }
}

/// Where the phone was, which way it looked and what it hit, for one target.
struct Mark { var from, along, hit: SIMD3<Float> }

/// Follows the phone (Filming) or your eyes (Eyes) and passes that to the PC.
final class Tracker: NSObject, ObservableObject, ARSessionDelegate {
    @Published var pc: PC? {
        didSet {
            UserDefaults.standard.set(pc?.url, forKey: "link")
            connected = false
            wrongCode = false
            link.open(pc)
        }
    }
    @Published var mode: Mode {
        didSet {
            guard mode != oldValue else { return }
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
            if running { begin() }
        }
    }
    @Published var look: Look {
        didSet {
            UserDefaults.standard.set(look.rawValue, forKey: "look")
            let look = look
            work.async { self.filter.look = look }
        }
    }
    @Published var steadyOn: Bool {
        didSet {
            UserDefaults.standard.set(steadyOn, forKey: "steady")
            let on = steadyOn
            work.async { self.steadying = on; self.steady.reset() }
        }
    }
    @Published private(set) var connected = false
    @Published private(set) var wrongCode = false
    @Published private(set) var distance: Float?      // to your eyes, or to the wall, metres
    @Published private(set) var spot = CGPoint(x: 0.5, y: 0.5) // face, or aiming point, in the camera view
    @Published private(set) var problem: String?
    // Filming
    @Published private(set) var target = 0            // 0...3: marking, 4: all marked
    @Published private(set) var size: String?         // the measured picture, once the PC agrees
    @Published private(set) var hint: String?         // why the phone is unsure where it is
    @Published private(set) var recordingSince: Date?
    @Published private(set) var note: String?
    @Published private(set) var lightLocked = false

    let preview = Preview()
    private let session = ARSession()
    private let link = Link()
    private let work = DispatchQueue(label: "tracking", qos: .userInteractive)
    private var running = false
    private var lastReply = Date.distantPast
    private var clock: Timer?

    // Only touched on the work queue
    private let recorder = Recorder()
    private let filter = Filter()
    private var steady = Steady()
    private var steadying = true
    private var metering = true         // keep the exposure set for the picture on the wall
    private var metered = CGPoint(x: -1, y: -1), meteredAt: TimeInterval = 0
    private var active = Mode.film
    private var aims: [Mark] = []       // the last moments of aiming
    private var marks: [Mark] = []
    private var anchor: ARAnchor?       // pinned to the wall, so map corrections do not shift the picture
    private var markID: Int?
    private var sendMarks = false
    private var angle: CGFloat = .pi / 2
    private var lastShown: TimeInterval = 0

    override init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .film
        let look = Look(rawValue: UserDefaults.standard.string(forKey: "look") ?? "") ?? .natural
        self.look = look
        let on = UserDefaults.standard.object(forKey: "steady") as? Bool ?? true
        steadyOn = on
        super.init()
        filter.look = look
        steadying = on
        session.delegate = self
        session.delegateQueue = work
        link.onReply = { [weak self] reply in self?.heard(reply) }
        if let text = UserDefaults.standard.string(forKey: "link"), let url = URL(string: text), let saved = PC(url: url) {
            pc = saved
        }
    }

    // MARK: Starting and stopping

    /// Called whenever the app comes to the front; a passing alert must not
    /// restart tracking, as that would throw the calibration away.
    func start() {
        guard !running else { return }
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.connected, Date().timeIntervalSince(self.lastReply) > 2.5 { self.connected = false }
        }
        link.open(pc)
        begin()
    }

    func stop() {
        guard running else { return }
        running = false
        if recordingSince != nil { record(false) }
        UIApplication.shared.isIdleTimerDisabled = false
        clock?.invalidate()
        session.pause()
        link.open(nil)
        connected = false
        distance = nil
    }

    private func begin() {
        if recordingSince != nil { record(false) }
        problem = nil; hint = nil; note = nil; distance = nil; lightLocked = false
        let mode = mode
        work.async { self.active = mode }
        startOver()
        #if targetEnvironment(simulator)
        pretend()
        #else
        switch mode {
        case .eyes:
            guard ARFaceTrackingConfiguration.isSupported else {
                problem = "This iPhone has no Face ID camera, which Eyes mode needs."
                return
            }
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
        case .film:
            let setup = ARWorldTrackingConfiguration()
            setup.worldAlignment = .gravity
            setup.isLightEstimationEnabled = false
            setup.planeDetection = [.vertical]
            let fast = ARWorldTrackingConfiguration.supportedVideoFormats.filter { $0.framesPerSecond >= 60 }
            // 1920 x 1080 upright is exactly what Reels and TikTok want
            if let format = fast.first(where: { $0.captureDeviceType == .builtInWideAngleCamera && $0.imageResolution == CGSize(width: 1920, height: 1080) }) {
                setup.videoFormat = format
            }
            if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { setup.frameSemantics = .sceneDepth }
            session.run(setup, options: [.resetTracking, .removeExistingAnchors])
            lockLight(false) // a lock from last time would otherwise stay
        }
        #endif
    }

    // MARK: Marking the wall

    func startOver() {
        target = 0; size = nil
        work.async {
            if let old = self.anchor { self.session.remove(anchor: old) }
            self.anchor = nil; self.markID = nil; self.sendMarks = false
            self.marks = []; self.aims = []
            self.steady.reset()
        }
    }

    /// Marks the target in the middle of the view.
    func mark() {
        note = nil
        work.async {
            guard self.marks.count < 4 else { return }
            let a = self.aims
            guard a.count >= 10 else { self.tell("Hold still for a moment, then tap again."); return }
            let n = Float(a.count)
            let hit = a.reduce(SIMD3<Float>.zero) { $0 + $1.hit } / n
            guard a.allSatisfy({ simd_distance($0.hit, hit) < 0.06 }) else { self.tell("Hold still, then tap again."); return }
            self.marks.append(Mark(from: a.reduce(.zero) { $0 + $1.from } / n,
                                   along: simd_normalize(a.reduce(.zero) { $0 + $1.along }), hit: hit))
            self.aims = []
            let count = self.marks.count
            if count == 4 { self.pin() }
            DispatchQueue.main.async { self.target = count }
        }
    }

    /// Ties the four marks to one point on the wall.
    private func pin() {
        let middle = marks.reduce(SIMD3<Float>.zero) { $0 + $1.hit } / 4
        var place = matrix_identity_float4x4
        place.columns.3 = SIMD4(middle, 1)
        marks = marks.map { Mark(from: $0.from - middle, along: $0.along, hit: $0.hit - middle) }
        let a = ARAnchor(name: "wall", transform: place)
        session.add(anchor: a)
        anchor = a
        markID = Int.random(in: 1...999_999_999)
        sendMarks = true
    }

    /// A short message that clears itself, so it never hides a tracking warning for long.
    private func tell(_ text: String) {
        DispatchQueue.main.async {
            self.note = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if self.note == text { self.note = nil } }
        }
    }

    private func heard(_ reply: Link.Reply) {
        work.async {
            switch reply {
            case .needMarks: self.sendMarks = true
            case .measured(let id, let w, let h) where id == self.markID:
                self.sendMarks = false
                let text = String(format: "Picture: %.2f x %.2f m", w, h)
                DispatchQueue.main.async { if self.size != text { self.size = text } }
            case .refused(let id, let why) where id == self.markID:
                self.markID = nil
                DispatchQueue.main.async { self.startOver() }
                self.tell(why)
            default: break
            }
        }
        DispatchQueue.main.async {
            self.lastReply = Date()
            let good = reply != .wrongCode
            if self.connected != good { self.connected = good }
            if self.wrongCode == good { self.wrongCode = !good }
        }
    }

    // MARK: Recording

    func record(_ on: Bool) {
        note = nil
        recordingSince = on ? Date() : nil
        work.async {
            if on { self.recorder.start(angle: self.angle) } else { self.recorder.stop { self.tell($0) } }
        }
    }

    /// Stops the camera brightening and dimming as the picture moves.
    func lockLight(_ on: Bool) {
        #if !targetEnvironment(simulator)
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
              (try? camera.lockForConfiguration()) != nil else { return }
        let light: AVCaptureDevice.ExposureMode = on ? .locked : .continuousAutoExposure
        let color: AVCaptureDevice.WhiteBalanceMode = on ? .locked : .continuousAutoWhiteBalance
        if camera.isExposureModeSupported(light) { camera.exposureMode = light }
        if camera.isWhiteBalanceModeSupported(color) { camera.whiteBalanceMode = color }
        // A touch darker than usual, so the glowing picture keeps its colours in a dark room
        if !on { camera.setExposureTargetBias(max(camera.minExposureTargetBias, -0.4), completionHandler: nil) }
        camera.unlockForConfiguration()
        #endif
        work.async { self.metering = !on; self.metered = CGPoint(x: -1, y: -1) }
        lightLocked = on
    }

    /// Auto exposure looks at the picture on the wall, wherever it is in the view,
    /// instead of at the dark room around it.
    private func meter(_ frame: ARFrame, _ wall: SIMD3<Float>) {
        guard metering, frame.timestamp - meteredAt > 0.4 else { return }
        let camera = frame.camera, size = camera.imageResolution
        let ahead = simd_dot(wall - place(camera.transform), -SIMD3(camera.transform.columns.2.x, camera.transform.columns.2.y, camera.transform.columns.2.z))
        guard ahead > 0.2 else { return }
        let p = camera.projectPoint(wall, orientation: .landscapeRight, viewportSize: size)
        let at = CGPoint(x: min(0.9, max(0.1, p.x / size.width)), y: min(0.9, max(0.1, p.y / size.height)))
        // Only when it has really moved: every change makes the camera measure afresh
        guard hypot(at.x - metered.x, at.y - metered.y) > 0.08 else { return }
        meteredAt = frame.timestamp
        guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
              device.isExposurePointOfInterestSupported, (try? device.lockForConfiguration()) != nil else { return }
        device.exposurePointOfInterest = at
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.unlockForConfiguration()
        metered = at
    }

    // MARK: Every camera picture

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        if active == .eyes { eyes(frame) } else { film(frame) }
    }

    private func eyes(_ frame: ARFrame) {
        guard let face = frame.anchors.lazy.compactMap({ $0 as? ARFaceAnchor }).first(where: { $0.isTracked }) else {
            link.send(nil)
            show(nil, .zero, frame.timestamp)
            return
        }
        let left = place(face.transform * face.leftEyeTransform)
        let right = place(face.transform * face.rightEyeTransform)
        link.send((left, right))
        let middle = (left + right) / 2
        show(simd_distance(middle, place(frame.camera.transform)), inView(middle, frame.camera), frame.timestamp)
    }

    private func film(_ frame: ARFrame) {
        // A frame of the front camera can still arrive just after switching
        guard frame.anchors.allSatisfy({ !($0 is ARFaceAnchor) }) else { return }
        let camera = frame.camera
        let from = place(camera.transform)
        let along = -simd_normalize(SIMD3(camera.transform.columns.2.x, camera.transform.columns.2.y, camera.transform.columns.2.z))
        let pinned = anchor.map { a in frame.anchors.first { $0.identifier == a.identifier }?.transform ?? a.transform }

        var sure = true, why: String?
        switch camera.trackingState {
        case .normal: break
        case .notAvailable: sure = false; why = "Starting…"
        case .limited(let reason):
            sure = pinned != nil && reason != .relocalizing && reason != .initializing
            switch reason {
            case .initializing: why = "Move the phone slowly from side to side."
            case .excessiveMotion: why = "Moving too fast."
            case .insufficientFeatures: why = "Too dark or too plain. Turn on a small lamp."
            case .relocalizing: why = "Finding its place again…"
            @unknown default: why = nil
            }
        }

        var away: Float?
        if marks.count < 4, sure, let d = depth(frame) ?? ray(from, along) {
            away = d
            aim(Mark(from: from, along: along, hit: from + along * d))
        } else if let pinned {
            away = simd_distance(from, place(pinned))
        }
        if let pinned { meter(frame, place(pinned)) }
        step(image: frame.capturedImage, camera: camera.transform, lens: camera.intrinsics, pinned: pinned, sure: sure, time: frame.timestamp)
        if why != hintNow {
            hintNow = why
            DispatchQueue.main.async { self.hint = why }
        }
        show(away, inView(from + along, camera), frame.timestamp)
    }
    private var hintNow: String?

    private func aim(_ m: Mark) {
        aims.append(m)
        if aims.count > 14 { aims.removeFirst() }
    }

    /// Tells the PC where the phone is, and shows and records the picture.
    private func step(image: CVPixelBuffer, camera: simd_float4x4, lens: simd_float3x3, pinned: simd_float4x4?, sure: Bool, time: TimeInterval) {
        if marks.count < 4 {
            link.send("\"f\":1,\"aim\":\(marks.count)")
        } else if let pinned, let id = markID {
            var text = "\"f\":1,\"id\":\(id)"
            if sure { text += ",\"p\":\(link.list(place(pinned.inverse * camera)))" }
            if sendMarks {
                text += ",\"c\":[" + marks.map {
                    "{\"o\":\(link.list($0.from)),\"d\":\(link.list($0.along)),\"p\":\(link.list($0.hit))}"
                }.joined(separator: ",") + "]"
            }
            link.send(text)
        }
        // Which way up the phone is held, from where the camera's own axes point
        let x = camera.columns.0.y, y = camera.columns.1.y
        if !recorder.isOn, max(abs(x), abs(y)) > 0.5 {
            angle = abs(x) > abs(y) ? (x < 0 ? .pi / 2 : -.pi / 2) : (y > 0 ? 0 : .pi)
        }
        // Not while marking: there the cross must sit exactly on the target
        var corners: Steady.Corners?
        if steadying, marks.count == 4 {
            let size = CGSize(width: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image))
            corners = steady.corners(camera: camera, lens: lens, size: size, time: time)
        }
        #if targetEnvironment(simulator)
        let began = ProcessInfo.processInfo.systemUptime
        defer { recorder.spent.append(ProcessInfo.processInfo.systemUptime - began) }
        #endif
        let picture = filter.apply(image, steady: corners)
        recorder.add(picture, at: time)
        preview.show(picture, at: time)
    }

    /// LiDAR distance straight ahead: the middle value of a small patch.
    private func depth(_ frame: ARFrame) -> Float? {
        guard let map = frame.sceneDepth?.depthMap else { return nil }
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), row = CVPixelBufferGetBytesPerRow(map)
        var values: [Float] = []
        for y in (h / 2 - 3)...(h / 2 + 3) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float32.self)
            for x in (w / 2 - 3)...(w / 2 + 3) where line[x].isFinite && line[x] > 0.2 { values.append(line[x]) }
        }
        guard values.count > 25 else { return nil }
        return values.sorted()[values.count / 2]
    }

    /// Without LiDAR: what ARKit thinks is straight ahead.
    private func ray(_ from: SIMD3<Float>, _ along: SIMD3<Float>) -> Float? {
        let query = ARRaycastQuery(origin: from, direction: along, allowing: .estimatedPlane, alignment: .any)
        return session.raycast(query).first.map { simd_distance(place($0.worldTransform), from) }
    }

    // MARK: Problems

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
        DispatchQueue.main.async { if self.running { self.begin() } }
    }

    // MARK: Helpers

    private func place(_ m: simd_float4x4) -> SIMD3<Float> {
        SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }

    /// A point in the room as a place in the upright camera picture, 0...1
    private func inView(_ p: SIMD3<Float>, _ camera: ARCamera) -> CGPoint {
        let r = camera.imageResolution
        let at = camera.projectPoint(p, orientation: .portrait, viewportSize: CGSize(width: r.height, height: r.width))
        return CGPoint(x: at.x / r.height, y: at.y / r.width)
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
    // The simulator has no camera, so the build check uses a made-up room:
    // a picture of 1.6 x 0.9 m on a wall 2 m ahead, and `-auto 1` does the tapping.
    private var pretender: Timer?
    private let free = DispatchSemaphore(value: 1) // like ARKit, skip a picture while the last one is being worked on
    private var ticks = 0
    private func pretend() {
        pretender?.invalidate()
        ticks = 0
        let auto = UserDefaults.standard.bool(forKey: "auto"), film = mode == .film
        pretender = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.ticks += 1
            let n = self.ticks, t = ProcessInfo.processInfo.systemUptime
            if self.free.wait(timeout: .now()) == .success {
                self.work.async {
                    film ? self.pretendFilm(t) : self.pretendEyes(t)
                    self.free.signal()
                }
            }
            guard auto, film else { return }
            if self.target < 4, n % 60 == 0 { self.mark() }
            if n == 420, self.size != nil { self.record(true) }
            if n == 660, self.recordingSince != nil { self.record(false) }
        }
    }

    private func pretendEyes(_ t: TimeInterval) {
        let x = Float(sin(t)) * 0.3
        link.send((SIMD3(x + 0.032, 0.4, 1.8), SIMD3(x - 0.032, 0.4, 1.8)))
        show(1.84, CGPoint(x: 0.5 + Double(x), y: 0.4), t)
    }

    private func pretendFilm(_ t: TimeInterval) {
        let done = marks.count == 4
        let from = done ? SIMD3<Float>(Float(sin(t)) * 0.8, 0.2, 0) : SIMD3<Float>(0.1, 0, 0)
        if !done {
            let corner: [(Float, Float)] = [(-1, 1), (1, 1), (1, -1), (-1, -1)]
            let (i, j) = corner[marks.count]
            let hit = SIMD3<Float>(i * 0.64, j * 0.36, -2)
            aim(Mark(from: from, along: simd_normalize(hit - from), hit: hit))
        }
        // held upright: the camera's x axis points at the floor
        var camera = simd_float4x4(columns: (SIMD4(0, -1, 0, 0), SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(from, 1)))
        camera.columns.3.w = 1
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1920, 1080, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let image = made else { return }
        CVPixelBufferLockBaseAddress(image, [])
        for plane in 0..<2 {
            let base = CVPixelBufferGetBaseAddressOfPlane(image, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(image, plane)
            for y in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
                memset(base + y * row, plane == 0 ? Int32((y / 5 + Int(t * 60)) % 200 + 20) : 120, row)
            }
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        // a shaking hand, for the stabilizer to work on
        let shake = simd_float4x4(simd_quatf(angle: Float(sin(t * 40)) * 0.01, axis: SIMD3<Float>(0, 1, 0)))
        let lens = simd_float3x3(columns: (SIMD3<Float>(1450, 0, 0), SIMD3<Float>(0, 1450, 0), SIMD3<Float>(960, 540, 1)))
        step(image: image, camera: camera * shake, lens: lens, pinned: anchor?.transform, sure: true, time: t)
        show(2, CGPoint(x: 0.5, y: 0.5), t)
    }
    #endif
}
