import CryptoKit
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

/// 同じネットワークにいる、ペアリングしたMacと Bonjour で見つけ合い、
/// 「こっちでキーが打たれた」「こっちでマウスが動いた」を暗号化して知らせ合う。
/// 双方向につながったら Bonjour の公開と検索を止め、切れたらまた始める。
/// 動かしてよいネットワークかどうかは、呼ぶ側 (NetworkPolicy) が決める。
@MainActor
final class PeerLink {
    @MainActor private final class Link {
        let connection: NWConnection
        let channel: SecureChannel
        init(_ connection: NWConnection, _ channel: SecureChannel) {
            self.connection = connection
            self.channel = channel
        }
    }

    private static let namePrefix = "k2-"
    private static let maxIncoming = 8
    private static let retryAfterMismatch = 30.0

    var myName: String
    var onMessage: (@MainActor (PeerMessage) -> Void)?
    var onPeersChanged: (@MainActor () -> Void)?
    /// 見つけた相手とコードが合わなかった
    private(set) var sawMismatch = false
    /// 自分を公開しているか
    var isAdvertising: Bool { listener != nil }
    /// 公開はやめて、相手が現れるのを待っているか
    var isWaiting: Bool { isRunning && !isLinked && listener == nil }

    private let serviceType: String
    private let instanceID = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
    private var key: SymmetricKey?
    /// 名乗りに使った乱数。個人情報は入れない。公開するたびに変える
    private var ownNames = Set<String>()
    /// つなごうとしたことのある相手。待機中は、初めて見る相手だけに反応する
    private var triedNames = Set<String>()
    private var searchUntil: Date?
    private let searchWindow: TimeInterval
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var outgoing: [String: Link] = [:]
    private var incoming: [ObjectIdentifier: Link] = [:]
    private var mismatchedAt: [String: Date] = [:]
    private var timer: Timer?

    init(name: String, serviceType: String = "_heyyokey._tcp", searchWindow: TimeInterval = 600) {
        self.searchWindow = searchWindow
        myName = name
        self.serviceType = serviceType
    }

    var isRunning: Bool { key != nil }
    var connectedCount: Int { outgoing.values.filter { $0.channel.isAuthenticated }.count }
    private var isLinked: Bool {
        connectedCount > 0 && incoming.values.contains { $0.channel.isAuthenticated }
    }

    /// ペアリングの鍵がないと始められない。始めるまではネットワークに何も出さない
    func start(key: SymmetricKey) {
        stop()
        self.key = key
        searchUntil = Date().addingTimeInterval(searchWindow)
        review()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.review() }
        }
    }

    /// 待機中なら、また自分を公開して探す
    func searchAgain() {
        guard isRunning, !isLinked else { return }
        searchUntil = Date().addingTimeInterval(searchWindow)
        review()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        key = nil
        stopSearching()
        let links = Array(outgoing.values) + Array(incoming.values)
        outgoing = [:]
        incoming = [:]
        links.forEach { $0.connection.cancel() }
        mismatchedAt = [:]
        ownNames = []
        triedNames = []
        searchUntil = nil
        sawMismatch = false
        onPeersChanged?()
    }

    func broadcast(_ msg: PeerMessage) {
        for link in outgoing.values { send(msg, on: link) }
    }

    // MARK: - 公開と検索

    /// 5秒ごとの見直し。つながっていれば隠れる。切れていれば、しばらく自分を公開して探す。
    /// 見つからなければ公開をやめ、相手が現れるのを待つだけにする
    private func review() {
        guard isRunning else { return }
        if isLinked {
            searchUntil = nil
            stopSearching()
            return
        }
        let until = searchUntil ?? Date().addingTimeInterval(searchWindow)
        searchUntil = until
        startBrowser()
        if Date() < until {
            if listener == nil { startListener() }
        } else if listener != nil {
            listener?.cancel()
            listener = nil
            onPeersChanged?()
        }
        if let browser { reconcile(browser.browseResults) }
    }

    private func startBrowser() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: Self.parameters())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.reconcile(results) }
        }
        b.stateUpdateHandler = { [weak self, weak b] state in
            MainActor.assumeIsolated {
                if case .failed = state, let self, let b, self.browser === b {
                    b.cancel()
                    self.browser = nil
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    private func stopSearching() {
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
    }

    private static func parameters() -> NWParameters {
        // 相手が黙って消えた (スリープなど) ことに気づけるようにする
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }

    // MARK: - listener (受信側)

    private func startListener() {
        do {
            let l = try NWListener(using: Self.parameters())
            let serviceName = Self.namePrefix + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
            ownNames.insert(serviceName)
            l.service = NWListener.Service(name: serviceName, type: serviceType)
            l.newConnectionHandler = { [weak self] conn in
                MainActor.assumeIsolated { self?.accept(conn) }
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                MainActor.assumeIsolated {
                    if case .failed = state, let self, let l, self.listener === l {
                        l.cancel()
                        self.listener = nil
                    }
                }
            }
            l.start(queue: .main)
            listener = l
        } catch {
            NSLog("HeyYoKey: listener error")
        }
    }

    private func accept(_ c: NWConnection) {
        guard let key, incoming.count < Self.maxIncoming else { return c.cancel() }
        let id = ObjectIdentifier(c)
        let link = Link(c, SecureChannel(role: .server, pairingKey: key, instanceID: instanceID))
        incoming[id] = link
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled:
                    c.cancel()
                    self?.incoming[id] = nil
                    self?.onPeersChanged?()
                default: break
                }
            }
        }
        c.start(queue: .main)
        receive(on: link)
        closeIfUnauthenticated(link)
    }

    // MARK: - browser (送信側)

    private func reconcile(_ results: Set<NWBrowser.Result>) {
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint,
                  !ownNames.contains(name), name.hasPrefix(Self.namePrefix), outgoing[name] == nil else { continue }
            if listener == nil {
                // 待機中に初めて見る相手が現れたら、こちらも公開してつなぎにいく
                guard !triedNames.contains(name) else { continue }
                searchUntil = Date().addingTimeInterval(searchWindow)
                startListener()
            }
            if let t = mismatchedAt[name], Date().timeIntervalSince(t) < Self.retryAfterMismatch { continue }
            connect(name: name, endpoint: r.endpoint)
        }
        onPeersChanged?()
    }

    private func connect(name: String, endpoint: NWEndpoint) {
        guard let key else { return }
        triedNames.insert(name)
        let c = NWConnection(to: endpoint, using: Self.parameters())
        let link = Link(c, SecureChannel(role: .client, pairingKey: key, instanceID: instanceID))
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    self.write(link.channel.start(), on: c)
                    self.closeIfUnauthenticated(link)
                case .waiting:
                    c.cancel() // 5秒ごとの見直しでつなぎ直す
                case .failed, .cancelled:
                    c.cancel()
                    if self.outgoing[name] === link { self.outgoing[name] = nil }
                default: break
                }
                self.onPeersChanged?()
            }
        }
        outgoing[name] = link
        c.start(queue: .main)
        receive(on: link, name: name)
    }

    // MARK: - 送受信

    private func receive(on link: Link, name: String? = nil) {
        let c = link.connection
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return c.cancel() }
                if let data, !data.isEmpty {
                    let wasAuthenticated = link.channel.isAuthenticated
                    do {
                        let out = try link.channel.receive(data)
                        if !out.send.isEmpty { self.write(out.send, on: c) }
                        if !wasAuthenticated && link.channel.isAuthenticated {
                            self.sawMismatch = false
                            if name != nil { self.send(PeerMessage(type: "hello", name: self.myName), on: link) }
                            self.onPeersChanged?()
                        }
                        for m in out.messages {
                            guard var msg = try? JSONDecoder().decode(PeerMessage.self, from: m) else { continue }
                            msg.name = String(msg.name.prefix(40))
                            self.onMessage?(msg)
                        }
                    } catch {
                        // 鍵が合わない・再送・改ざん。合図としては扱わず、すぐ切る
                        if let name, !wasAuthenticated {
                            self.mismatchedAt[name] = Date()
                            if case SecureChannel.Failure.authentication = error { self.sawMismatch = true }
                        }
                        return c.cancel()
                    }
                }
                if isComplete || error != nil { return c.cancel() }
                self.receive(on: link, name: name)
            }
        }
    }

    private func closeIfUnauthenticated(_ link: Link) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated {
                if !link.channel.isAuthenticated { link.connection.cancel() }
            }
        }
    }

    private func send(_ msg: PeerMessage, on link: Link) {
        var msg = msg
        msg.name = String(msg.name.prefix(40))
        guard link.channel.isAuthenticated, let json = try? JSONEncoder().encode(msg),
              let data = try? link.channel.seal(json) else { return }
        write(data, on: link.connection)
    }

    private func write(_ data: Data, on c: NWConnection) {
        c.send(content: data, completion: .contentProcessed { _ in })
    }
}
