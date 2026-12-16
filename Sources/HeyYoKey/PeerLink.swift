import Foundation
import Network

struct PeerMessage: Codable {
    /// "hello" / "key" / "mouse" / "state"
    var type: String
    var name: String
    /// key: 一定時間ぶりの打ち始めか
    var burst: Bool?
    /// key: 誤爆ガードで入力を止めたか
    var blocked: Bool?
    /// state: キーボードが自分につながっているか
    var here: Bool?
    /// state: その「つながってる」根拠が何秒前のものか (時計のずれに左右されないよう相対秒で送る)
    var age: Double?
}

/// 同じネットワークにいるもう一方のMacと Bonjour で見つけ合い、
/// 「こっちでキーが打たれた」「こっちでマウスが動いた」を知らせ合う。
@MainActor
final class PeerLink {
    static let serviceType = "_heyyokey._tcp"

    var myName: String
    var onMessage: (@MainActor (PeerMessage) -> Void)?
    var onPeersChanged: (@MainActor () -> Void)?

    private let serviceName = "HeyYoKey-" + UUID().uuidString.prefix(8)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var outgoing: [String: NWConnection] = [:]
    private var incoming: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    private var timer: Timer?

    init(name: String) { myName = name }

    var connectedCount: Int { outgoing.values.filter { $0.state == .ready }.count }

    func start() {
        guard browser == nil else { return }
        startListener()
        let b = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.reconcile(results) }
        }
        b.start(queue: .main)
        browser = b
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.listener == nil { self.startListener() }
                if let b = self.browser { self.reconcile(b.browseResults) }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
        for c in Array(outgoing.values) + Array(incoming.values) { c.cancel() }
        outgoing = [:]
        incoming = [:]
        buffers = [:]
        onPeersChanged?()
    }

    func broadcast(_ msg: PeerMessage) {
        for c in outgoing.values where c.state == .ready { send(msg, on: c) }
    }

    // MARK: - listener (受信側)

    private func startListener() {
        do {
            let l = try NWListener(using: .tcp)
            l.service = NWListener.Service(name: serviceName, type: Self.serviceType)
            l.newConnectionHandler = { [weak self] conn in
                MainActor.assumeIsolated { self?.accept(conn) }
            }
            l.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    if case .failed = state {
                        self?.listener?.cancel()
                        self?.listener = nil
                    }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            NSLog("HeyYoKey: listener error \(error)")
        }
    }

    private func accept(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        incoming[id] = c
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled:
                    self?.incoming[id] = nil
                    self?.buffers[id] = nil
                default: break
                }
            }
        }
        c.start(queue: .main)
        receive(on: c)
    }

    private func receive(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                let id = ObjectIdentifier(c)
                if let data, !data.isEmpty {
                    var buf = (self.buffers[id] ?? Data()) + data
                    while let nl = buf.firstIndex(of: 0x0A) {
                        let line = Data(buf[buf.startIndex..<nl])
                        buf = Data(buf[buf.index(after: nl)...])
                        if let msg = try? JSONDecoder().decode(PeerMessage.self, from: line) {
                            self.onMessage?(msg)
                        }
                    }
                    self.buffers[id] = buf
                }
                if isComplete || error != nil {
                    c.cancel()
                    return
                }
                self.receive(on: c)
            }
        }
    }

    // MARK: - browser (送信側)

    private func reconcile(_ results: Set<NWBrowser.Result>) {
        var seen = Set<String>()
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint,
                  name != serviceName, name.hasPrefix("HeyYoKey-") else { continue }
            seen.insert(name)
            if outgoing[name] == nil { connect(name: name, endpoint: r.endpoint) }
        }
        for (name, c) in outgoing where !seen.contains(name) {
            c.cancel()
            outgoing[name] = nil
        }
        onPeersChanged?()
    }

    private func connect(name: String, endpoint: NWEndpoint) {
        let c = NWConnection(to: endpoint, using: .tcp)
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.send(PeerMessage(type: "hello", name: self.myName), on: c)
                case .waiting:
                    c.cancel() // 5秒ごとの見直しでつなぎ直す
                case .failed, .cancelled:
                    if self.outgoing[name] === c { self.outgoing[name] = nil }
                default: break
                }
                self.onPeersChanged?()
            }
        }
        outgoing[name] = c
        c.start(queue: .main)
    }

    private func send(_ msg: PeerMessage, on c: NWConnection) {
        guard var data = try? JSONEncoder().encode(msg) else { return }
        data.append(0x0A)
        c.send(content: data, completion: .contentProcessed { _ in })
    }
}
