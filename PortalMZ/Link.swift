import Foundation
import Network

/// The PC's address and pairing code, from the QR code or typed in.
struct PC: Equatable {
    var host: String
    var port: UInt16
    var code: String

    init?(host: String, port: UInt16 = 5231, code: String) {
        let h = host.trimmingCharacters(in: .whitespaces), c = code.trimmingCharacters(in: .whitespaces)
        guard IPv4Address(h) != nil, c.count == 6, c.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.host = h; self.port = port; self.code = c
    }

    /// portalmz://192.168.0.10:5231?k=123456
    init?(url: URL) {
        guard url.scheme == "portalmz", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, let code = parts.queryItems?.first(where: { $0.name == "k" })?.value,
              let port = UInt16(exactly: parts.port ?? 5231) else { return nil }
        self.init(host: host, port: port, code: code)
    }

    var url: String { "portalmz://\(host):\(port)?k=\(code)" }
}

/// Sends eye positions to the PC as small UDP packets: a lost one is simply
/// skipped, so the picture never waits for old positions.
final class Link {
    enum Reply: Equatable {
        case ok, wrongCode
        case needMarks                              // the PC was restarted and forgot the wall
        case measured(id: Int, width: Double, height: Double)
        case refused(id: Int, why: String)

        init(_ text: String) {
            let words = text.split(separator: " ", maxSplits: 2).map(String.init)
            switch words.first {
            case "code": self = .wrongCode
            case "need": self = .needMarks
            case "cal" where words.count == 3:
                let size = words[2].split(separator: " ").compactMap { Double($0) }
                if let id = Int(words[1]), size.count == 2 { self = .measured(id: id, width: size[0], height: size[1]) } else { self = .ok }
            case "bad" where words.count == 3: self = .refused(id: Int(words[1]) ?? -1, why: words[2])
            default: self = .ok
            }
        }
    }
    var onReply: ((Reply) -> Void)?

    private let queue = DispatchQueue(label: "link", qos: .userInteractive)
    private var connection: NWConnection?
    private var pc: PC?
    private var seq = 0
    private var ready = false

    func open(_ pc: PC?) {
        queue.async {
            self.pc = pc
            self.connect()
        }
    }

    private func connect() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        ready = false
        guard let pc, let port = NWEndpoint.Port(rawValue: pc.port) else { return }
        let settings = NWParameters.udp
        settings.serviceClass = .interactiveVideo
        let c = NWConnection(host: NWEndpoint.Host(pc.host), port: port, using: settings)
        connection = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.connection else { return }
            switch state {
            case .ready: self.ready = true
            case .failed:
                self.ready = false
                self.queue.asyncAfter(deadline: .now() + 1) { if c === self.connection { self.connect() } }
            default: self.ready = false
            }
        }
        listen(c)
        c.start(queue: queue)
    }

    private func listen(_ c: NWConnection) {
        c.receiveMessage { [weak self, weak c] data, _, _, error in
            guard let self, let c, c === self.connection else { return }
            if let data, let text = String(data: data, encoding: .utf8) {
                self.onReply?(Reply(text))
            }
            if error == nil {
                self.listen(c)
            } else {
                // e.g. the portal was closed on the PC: start afresh shortly
                self.queue.asyncAfter(deadline: .now() + 1) { if c === self.connection { self.connect() } }
            }
        }
    }

    /// Eye positions in metres, or nil when no face is visible.
    func send(_ eyes: (left: SIMD3<Float>, right: SIMD3<Float>)?) {
        if let e = eyes { send("\"l\":\(list(e.left)),\"r\":\(list(e.right))") } else { send("\"lost\":true") }
    }

    func list(_ v: SIMD3<Float>) -> String { "[\(v.x),\(v.y),\(v.z)]" }

    func send(_ body: String) {
        queue.async {
            guard self.ready, let c = self.connection, let pc = self.pc else { return }
            self.seq += 1
            let text = "{\"k\":\"\(pc.code)\",\"s\":\(self.seq),\(body)}"
            c.send(content: Data(text.utf8), completion: .idempotent)
        }
    }
}
