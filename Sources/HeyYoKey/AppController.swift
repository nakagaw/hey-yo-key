import AppKit
import CryptoKit
import ServiceManagement

/// アプリ本体。状態を持って、メニューバー表示・警告表示・もう一方のMacとの連絡をまとめる。
@MainActor
final class AppController: NSObject, NSMenuDelegate {
    static var shared: AppController?

    enum Link {
        case here       // このMacにつながってる
        case elsewhere  // もう一方のMacにつながってる
        case absent     // つながってない (スリープか切り替え。相手から連絡がなくて区別できない)
        case unknown    // レシーバーはあるけど、まだどっちか分からない
    }

    private let kb = KeyboardMonitor()
    private let peer = PeerLink(name: Defaults.macName)
    private let overlay = Overlay()
    private let keyGuard = KeyGuard()
    private var statusItem: NSStatusItem!
    private let launchedAt = Date()

    private var learning = false
    private var lastTargetKey: Date?
    private var btConnectedAt: Date?
    /// レシーバーが「別の接続先へ切り替わった」信号を出した時刻
    private var leftAt: Date?
    private var wasPresent = false
    private var peerClaimAt: Date?
    private var peerMouseAt: Date?
    private var peerName: String?
    private var prevMouseIdle: Double = 0
    private var lastMouseBanner = Date.distantPast
    private var lastPeerKeyBanner = Date.distantPast
    private var lastBlockedNotice = Date.distantPast
    private var lastSentMouse = Date.distantPast
    private var lastSentKey = Date.distantPast
    private var lastLink: Link = .unknown
    private var lastPeerCount = 0
    /// もう一方のMacとペアリング済みか (鍵がキーチェーンにある)
    private var paired = PairingStore.exists
    private var keyUnreadable = false
    private var peerGen = 0
    private var peerKey: SymmetricKey?
    private let network = NetworkWatcher()
    private var policy = NetworkPolicy(known: Defaults.knownNetworks)
    private var networkDecision = NetworkPolicy.Decision.undetermined
    /// いま知らせ合いを動かしているネットワーク
    private var activeNetwork: Set<String>?
    private var ticks = 0
    /// 戻ってきたときの「ヘイヨー」
    private let heyYo = Bundle.main.url(forResource: "heyyo", withExtension: "wav", subdirectory: "sounds")
        .flatMap { NSSound(contentsOf: $0, byReference: false) }
    /// このMacのマウスをこれだけ触っていなければ「離れていた」とみなす秒数 (警告用)
    private static let awaySeconds = 5.0
    private var keyPressed = false
    private var pressGen = 0
    private var hadInputPermission = KeyboardMonitor.hasInputMonitoringPermission

    private var otherName: String { peerName ?? "もう一方のMac" }

    // MARK: - 起動

    func start() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        kb.onKeyDown = { [weak self] info in self?.keyDown(info) }
        kb.onDevicesChanged = { [weak self] in self?.devicesChanged() }
        kb.onSwitchAway = { [weak self] in
            self?.leftAt = Date()
            self?.refresh()
        }
        peer.onMessage = { [weak self] msg in self?.peerMessage(msg) }
        peer.onPeersChanged = { [weak self] in
            self?.rememberNetworkIfLinked()
            self?.refresh()
        }
        network.onChange = { [weak self] in self?.applyNetwork() }
        network.start()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.peer.searchAgain() }
        }
        keyGuard.shouldBlock = { [weak self] in self?.userIsLookingAtPeer() ?? false }
        keyGuard.onBlocked = { [weak self] in self?.blockedNotice() }

        if !KeyboardMonitor.hasInputMonitoringPermission {
            KeyboardMonitor.requestInputMonitoringPermission()
        }
        kb.start()
        if linkOn {
            startPeer()
            if Defaults.guardMode { setGuard(true) }
        } else if Defaults.peerLink {
            // 1.0.0 で知らせ合いをオンにしていた人。ペアリングするまでは通信しない
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.paired else { return }
                    self.show(.note, text: "もう一方のMacと使うには、メニューからペアリングしてね")
                }
            }
        }

        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        refresh()
    }

    private var linkOn: Bool { paired && Defaults.peerLink }

    // MARK: - 判定

    private func isTarget(_ i: KeyboardInfo) -> Bool {
        let keys = Defaults.targetKeys
        if !keys.isEmpty { return keys.contains(i.id) }
        let p = i.product.lowercased()
        return p.contains("nuphy") || p.contains("air65") || p.contains("air75") || p.contains("air96")
    }

    private var targets: [KeyboardInfo] { kb.keyboards.filter(isTarget) }
    private var targetPresent: Bool { !targets.isEmpty }

    /// 「このMacにつながってる」と言える一番新しい根拠の時刻
    private var localClaimAt: Date? { [lastTargetKey, btConnectedAt].compactMap { $0 }.max() }

    private var link: Link {
        let local = localClaimAt
        if let p = peerClaimAt, local.map({ p > $0 }) ?? true { return .elsewhere }
        if let l = leftAt, local.map({ l > $0 }) ?? true { return .elsewhere }
        if !targetPresent { return .absent }
        if local != nil { return .here }
        return .unknown
    }

    /// このMacのマウス/トラックパッドが最後に動いてからの秒数
    private func mouseIdle() -> Double {
        let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel]
        return types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }

    /// ユーザーはもう一方のMacを見てる (向こうのマウスの方が最近動いた)
    private func userIsLookingAtPeer() -> Bool {
        guard let pm = peerMouseAt else { return false }
        let since = Date().timeIntervalSince(pm)
        return since < 10 && since < mouseIdle()
    }

    /// ユーザーはこのMacを見てる
    private func userIsLookingHere() -> Bool {
        let idle = mouseIdle()
        guard idle < 10 else { return false }
        guard let pm = peerMouseAt else { return true }
        return idle <= Date().timeIntervalSince(pm)
    }

    // MARK: - イベント

    private func keyDown(_ info: KeyboardInfo) {
        if learning {
            learning = false
            Defaults.targetKeys = [info.id]
            show(.note, text: "「\(info.product)」を登録したよ")
            devicesChanged()
            return
        }
        guard isTarget(info) else { return }

        let now = Date()
        let before = link
        let gap = lastTargetKey.map { now.timeIntervalSince($0) } ?? .infinity
        let burst = gap >= Defaults.idleSeconds || before != .here
        lastTargetKey = now

        let blocked = Defaults.guardMode && keyGuard.isRunning
            && (keyGuard.locked || (burst && userIsLookingAtPeer()))
        if burst && !blocked {
            // 向こうから戻ってきたときは refresh() が「戻ってきた」を出す
            // Bluetooth でつながった直後の1打も同じ
            let justBack = before == .elsewhere || btConnectedAt.map { now.timeIntervalSince($0) < 3 } ?? false
            if Defaults.popOnTyping && !justBack { show(.typing) }
            if Defaults.sound && !justBack { play("Tink") }
        }
        if burst || now.timeIntervalSince(lastSentKey) > 1 {
            peer.broadcast(PeerMessage(type: "key", name: Defaults.macName, burst: burst, blocked: blocked))
            lastSentKey = now
        }
        refresh()
    }

    private func devicesChanged() {
        let present = targetPresent
        if present && !wasPresent && targets.contains(where: { $0.isBluetooth }) {
            // Bluetooth でつながった = このMacが接続先になった
            btConnectedAt = Date()
        }
        if !present { btConnectedAt = nil }
        wasPresent = present
        refresh()
    }

    private func peerMessage(_ m: PeerMessage) {
        let now = Date()
        peerName = m.name
        switch m.type {
        case "key":
            peerClaimAt = now
            // こっちの画面を見ながら打ったのに、文字は向こうに入ってる。一番危ない瞬間
            if Defaults.mouseWarning, userIsLookingHere(),
               m.burst == true || now.timeIntervalSince(lastPeerKeyBanner) > 4 {
                lastPeerKeyBanner = now
                show(.warning, text: m.blocked == true
                    ? "\(m.name) で入力を止めたよ"
                    : "その入力、\(m.name) に入ってるよ")
                if Defaults.sound { play("Basso") }
            }
        case "mouse":
            peerMouseAt = now
        case "state", "hello":
            if m.here == true {
                let claim = now.addingTimeInterval(-(m.age ?? 0))
                if peerClaimAt.map({ claim > $0 }) ?? true { peerClaimAt = claim }
            }
        default:
            break
        }
        refresh()
    }

    private func blockedNotice() {
        let now = Date()
        guard now.timeIntervalSince(lastBlockedNotice) > 1.5 else { return }
        lastBlockedNotice = now
        show(.warning, text: "入力を止めたよ。ここで打つならマウスを動かしてね")
        if Defaults.sound { play("Funk") }
    }

    private func tick() {
        ticks += 1
        let idle = mouseIdle()
        let now = Date()
        if idle < 0.5 {
            if keyGuard.locked { keyGuard.unlock() }
            if now.timeIntervalSince(lastSentMouse) > 1 {
                peer.broadcast(PeerMessage(type: "mouse", name: Defaults.macName))
                lastSentMouse = now
            }
            // しばらく触ってなかったこのMacに戻ってきた
            if prevMouseIdle >= Self.awaySeconds, Defaults.mouseWarning, link == .elsewhere,
               now.timeIntervalSince(lastMouseBanner) > 5 {
                lastMouseBanner = now
                show(.warning, text: "キーボードは \(otherName) につながってるよ")
            }
        }
        prevMouseIdle = idle

        if ticks % 15 == 0 {
            // 起動中に入力監視が許可されたら、開き直して読み取りを始める
            let granted = KeyboardMonitor.hasInputMonitoringPermission
            if granted && !hadInputPermission { kb.reopen() } else if !kb.isOpen { kb.open() }
            hadInputPermission = granted
            if linkOn && Defaults.guardMode && !keyGuard.isRunning && KeyGuard.hasAccessibilityPermission {
                keyGuard.setEnabled(true)
            }
            refresh()
        }
    }

    // MARK: - 表示

    private func refresh() {
        let now = link
        let settled = Date().timeIntervalSince(launchedAt) > 3
        if now != lastLink {
            // Bluetooth は離れると「未接続」になるので、つながり直したときも「戻ってきた」とみなす
            let reconnected = lastLink == .absent && btConnectedAt != nil && localClaimAt == btConnectedAt
            if settled && now == .here && (lastLink == .elsewhere || reconnected) {
                show(.back)
                playHeyYo()
            } else if settled && now == .elsewhere && lastLink == .here {
                show(.away)
            }
            lastLink = now
            broadcastState()
        }
        let count = peer.connectedCount
        if count > lastPeerCount { broadcastState() }
        lastPeerCount = count
        updateStatusTitle()
    }

    private func broadcastState() {
        var m = PeerMessage(type: "state", name: Defaults.macName, here: link == .here)
        if link == .here, let c = localClaimAt { m.age = Date().timeIntervalSince(c) }
        peer.broadcast(m)
    }

    private func updateStatusTitle() {
        guard let button = statusItem.button else { return }
        // キーキャップ1個の色だけで表す。未接続・まだ分からないときは枠だけ
        let (color, text): (NSColor?, String) = switch link {
        case .here: (Palette.here, "キーボードはこのMac")
        case .elsewhere: (Palette.elsewhere, "キーボードは \(otherName)")
        case .absent, .unknown: (nil, "キーボードの接続先は不明")
        }
        button.image = KeycapIcon.image(color: color, pressed: keyPressed, description: text)
        button.imagePosition = .imageOnly
        button.toolTip = text
    }

    /// メニューバーのキーキャップを押し込んで、そこから YOSHIO を出す
    private func show(_ scene: PopScene, text: String? = nil) {
        overlay.pop(scene, text: text, from: statusItem.button)
        keyPressed = true
        updateStatusTitle()
        pressGen += 1
        let gen = pressGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pressGen == gen else { return }
                self.keyPressed = false
                self.updateStatusTitle()
            }
        }
    }

    private func play(_ name: String) {
        NSSound(named: NSSound.Name(name))?.play()
    }

    // MARK: - メニュー

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let statusText: String = switch link {
        case .here: "キーボードはこのMacにつながってる"
        case .elsewhere: "キーボードは \(otherName) につながってる"
        case .absent: "キーボードはつながってない (スリープ中かも)"
        case .unknown: "まだ分からない (キーを1つ押すと分かるよ)"
        }
        menu.addItem(info(statusText))
        if linkOn {
            menu.addItem(info("このMac: \(Defaults.macName)"))
            menu.addItem(info(peerStatus))
        }
        if !kb.isOpen || !KeyboardMonitor.hasInputMonitoringPermission {
            menu.addItem(ClosureMenuItem("⚠ 入力監視の権限が必要。ここから設定を開く") {
                KeyboardMonitor.requestInputMonitoringPermission()
                Self.openSettings("Privacy_ListenEvent")
            })
        }
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem("キーボードを登録 (次に押したキーで)…") { [weak self] in
            self?.learning = true
            self?.show(.note, text: "登録したいキーボードのキーを1つ押してね")
        })
        let listItem = NSMenuItem(title: "見つかったキーボード", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for k in kb.keyboards {
            let label = "\(k.product)  [\(k.transport.isEmpty ? "?" : k.transport)]"
            sub.addItem(ClosureMenuItem(label, checked: isTarget(k)) { [weak self] in
                var keys = Defaults.targetKeys
                if keys.contains(k.id) { keys.removeAll { $0 == k.id } } else { keys.append(k.id) }
                Defaults.targetKeys = keys
                self?.devicesChanged()
            })
        }
        if kb.keyboards.isEmpty { sub.addItem(info("(見つからない)")) }
        listItem.submenu = sub
        menu.addItem(listItem)
        if !Defaults.targetKeys.isEmpty {
            menu.addItem(ClosureMenuItem("登録を消す (名前で自動判別に戻す)") { [weak self] in
                Defaults.targetKeys = []
                self?.devicesChanged()
            })
        }
        menu.addItem(.separator())

        menu.addItem(ClosureMenuItem("打ち始めに YOSHIO を出す", checked: Defaults.popOnTyping) {
            Defaults.popOnTyping.toggle()
        })
        menu.addItem(ClosureMenuItem("音を鳴らす", checked: Defaults.sound) {
            Defaults.sound.toggle()
        })
        menu.addItem(ClosureMenuItem("見てる画面に「向こうに入ってるよ」を出す", checked: Defaults.mouseWarning) {
            Defaults.mouseWarning.toggle()
        })
        menu.addItem(heyYoVolumeItem())
        if paired {
            menu.addItem(ClosureMenuItem("もう一方のMacと知らせ合う", checked: Defaults.peerLink) { [weak self] in
                self?.setPeerLink(!Defaults.peerLink)
            })
        }
        if linkOn {
            if networkDecision == .unknownNetwork {
                menu.addItem(ClosureMenuItem("このネットワークでも知らせ合う") { [weak self] in self?.useThisNetwork() })
            } else if networkDecision == .allowed, peer.isWaiting {
                menu.addItem(ClosureMenuItem("もう一度探す") { [weak self] in self?.peer.searchAgain() })
            }
            if !policy.known.isEmpty {
                menu.addItem(ClosureMenuItem("覚えたネットワークを消す") { [weak self] in self?.forgetNetworks() })
            }
        }
        menu.addItem(ClosureMenuItem(paired ? "ペアリングを解除…" : "もう一方のMacとペアリング…") { [weak self] in
            guard let self else { return }
            if self.paired { self.unpair() } else { self.pair() }
        })
        if linkOn {
            // 向こうのマウスの動きを手がかりにするので、知らせ合っているときだけ使える
            menu.addItem(ClosureMenuItem("誤爆ガード (向こうを見てる時の打ち始めを止める)", checked: Defaults.guardMode) { [weak self] in
                self?.setGuard(!Defaults.guardMode)
            })
        }
        let idleItem = NSMenuItem(title: "YOSHIO を出す間隔", action: nil, keyEquivalent: "")
        let idleMenu = NSMenu()
        for s in [5.0, 10, 15, 30, 60] {
            idleMenu.addItem(ClosureMenuItem("\(Int(s)) 秒以上あいたら", checked: Defaults.idleSeconds == s) {
                Defaults.idleSeconds = s
            })
        }
        idleItem.submenu = idleMenu
        menu.addItem(idleItem)
        if linkOn {
            menu.addItem(ClosureMenuItem("このMacの名前を変える…") { [weak self] in self?.rename() })
        }
        menu.addItem(ClosureMenuItem("ログイン時に起動", checked: SMAppService.mainApp.status == .enabled) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                NSLog("HeyYoKey: login item error \(error)")
            }
        })
        let testItem = NSMenuItem(title: "表示テスト", action: nil, keyEquivalent: "")
        let testMenu = NSMenu()
        testMenu.addItem(ClosureMenuItem("このMacで打ち始めた") { [weak self] in
            self?.show(.typing)
        })
        testMenu.addItem(ClosureMenuItem("このMacに戻ってきた") { [weak self] in
            self?.show(.back)
            self?.playHeyYo()
        })
        testMenu.addItem(ClosureMenuItem("もう一方のMacへ切り替えた") { [weak self] in
            self?.show(.away)
        })
        testMenu.addItem(ClosureMenuItem("警告: つながってるのは向こう") { [weak self] in
            guard let self else { return }
            self.show(.warning, text: "キーボードは \(self.otherName) につながってるよ")
        })
        testItem.submenu = testMenu
        menu.addItem(testItem)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("入力監視の設定を開く") { Self.openSettings("Privacy_ListenEvent") })
        menu.addItem(ClosureMenuItem("アクセシビリティの設定を開く") { Self.openSettings("Privacy_Accessibility") })
        menu.addItem(ClosureMenuItem("終了") { NSApp.terminate(nil) })
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    // MARK: - ヘイヨー

    private func playHeyYo() {
        guard Defaults.sound, Defaults.heyYoVolume > 0, let heyYo else { return }
        heyYo.stop()
        heyYo.volume = Float(Defaults.heyYoVolume)
        heyYo.play()
    }

    private func heyYoVolumeItem() -> NSMenuItem {
        let item = NSMenuItem(title: "「ヘイヨー」の音量", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        if !Defaults.sound { sub.addItem(info("「音を鳴らす」がオフなので、いまは鳴らないよ")) }
        for (title, volume) in [("大", 1.0), ("中", 0.4), ("小", 0.15), ("オフ", 0.0)] {
            sub.addItem(ClosureMenuItem(title, checked: Defaults.heyYoVolume == volume) { [weak self] in
                Defaults.heyYoVolume = volume
                self?.playHeyYo()
            })
        }
        item.submenu = sub
        return item
    }

    // MARK: - もう一方のMac

    private func setPeerLink(_ on: Bool) {
        Defaults.peerLink = on
        if on {
            startPeer()
            if Defaults.guardMode { setGuard(true) }
        } else {
            stopPeer()
        }
        refresh()
    }

    private func stopPeer() {
        peerGen += 1
        peerKey = nil
        policy.trial = nil
        pausePeer()
        keyGuard.setEnabled(false)
    }

    private func pausePeer() {
        activeNetwork = nil
        peer.stop()
        // 相手の最後の連絡は残しておく。通信が切れただけで「戻ってきた」と間違えないように
        if let p = peerClaimAt { leftAt = max(leftAt ?? p, p) }
        peerClaimAt = nil
        peerMouseAt = nil
        peerName = nil
    }

    // MARK: - ネットワークごとの開始と停止

    private var currentNetwork: Set<String>? {
        guard let peerKey, let sigs = network.signatures else { return nil }
        return NetworkWatcher.fingerprints(sigs, key: peerKey)
    }

    /// 覚えたネットワークにいる間だけ動かす。それ以外では何も出さない
    private func applyNetwork() {
        guard linkOn, let peerKey else { return }
        let current = currentNetwork
        networkDecision = policy.decide(current)
        if networkDecision == .allowed {
            if activeNetwork != current || !peer.isRunning {
                pausePeer()
                activeNetwork = current
                peer.start(key: peerKey)
            }
        } else if activeNetwork != nil || peer.isRunning {
            pausePeer()
        }
        refresh()
    }

    /// 相手とつながれた場所を覚える
    private func rememberNetworkIfLinked() {
        guard peer.connectedCount > 0, let activeNetwork, !activeNetwork.isSubset(of: policy.known) else { return }
        policy.known.formUnion(activeNetwork)
        policy.trial = nil
        Defaults.knownNetworks = policy.known
    }

    private func useThisNetwork() {
        guard let current = currentNetwork else { return }
        policy.known.formUnion(current)
        Defaults.knownNetworks = policy.known
        applyNetwork()
    }

    private func forgetNetworks() {
        policy = NetworkPolicy(known: [])
        Defaults.knownNetworks = []
        applyNetwork()
    }

    /// 保存してある鍵で知らせ合いを始める。ペアリングしていなければ何もしない
    private func startPeer() {
        guard paired else { return }
        peerGen += 1
        let gen = peerGen
        // キーチェーンの確認ダイアログが出ると返ってこないので、裏で読む
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let key = PairingStore.load()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.peerGen == gen, Defaults.peerLink else { return }
                    self.keyUnreadable = key == nil
                    self.peerKey = key
                    self.applyNetwork()
                }
            }
        }
    }

    private var peerStatus: String {
        if keyUnreadable { return "相手: ペアリングの情報を読めない (解除して、やり直してね)" }
        guard peerKey != nil else { return "相手: 準備中" }
        switch networkDecision {
        case .unknownNetwork: return "相手: 覚えていないネットワークなので休み中"
        case .undetermined: return "相手: ネットワークを見分けられないので休み中"
        case .allowed: break
        }
        if peer.connectedCount > 0 { return "相手: \(otherName) と連絡できてる" }
        if peer.sawMismatch { return "相手: コードが違うMacがいる (両方で同じコードにしてね)" }
        if peer.isWaiting { return "相手: 見つからないので待機中 (現れたら自動でつながるよ)" }
        return "相手: 探してる (同じネットワークで起動してね)"
    }

    private func pair() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "もう一方のMacとペアリング"
        alert.informativeText = "片方のMacでコードを作って、もう片方に同じコードを入力してね。キーを打ったことやマウスが動いたことを、暗号化して2台で知らせ合うよ。"
        alert.addButton(withTitle: "コードを作る")
        alert.addButton(withTitle: "コードを入力")
        alert.addButton(withTitle: "キャンセル")
        switch alert.runModal() {
        case .alertFirstButtonReturn: createCode()
        case .alertSecondButtonReturn: enterCode()
        default: break
        }
    }

    private func createCode() {
        let code = PairingCode.generate()
        let alert = NSAlert()
        alert.messageText = "ペアリングのコード"
        alert.informativeText = "もう一方のMacで「コードを入力」を選んで、このコードを入れてね。閉じたあとは見られないので、先にメモしておいてね。"
        let label = NSTextField(labelWithString: code)
        label.font = .monospacedSystemFont(ofSize: 20, weight: .semibold)
        label.isSelectable = true
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 0, width: 280, height: 28)
        alert.accessoryView = label
        alert.addButton(withTitle: "このコードにする")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn, let plain = PairingCode.normalize(code) else { return }
        finishPairing(PairingCode.key(from: plain))
    }

    private func enterCode() {
        var typed = ""
        var message = "もう一方のMacに表示されたコードを入れてね。大文字と小文字は区別しないよ。"
        while true {
            let alert = NSAlert()
            alert.messageText = "コードを入力"
            alert.informativeText = message
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
            field.font = .monospacedSystemFont(ofSize: 15, weight: .regular)
            field.placeholderString = "XXXX-XXXX-XXXX-XXXX"
            field.stringValue = typed
            alert.accessoryView = field
            alert.addButton(withTitle: "ペアリング")
            alert.addButton(withTitle: "キャンセル")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            typed = field.stringValue
            if let plain = PairingCode.normalize(typed) {
                finishPairing(PairingCode.key(from: plain))
                return
            }
            message = "コードが違うみたい。英数字16文字を、もう一度確かめてね。"
        }
    }

    private func finishPairing(_ key: SymmetricKey) {
        guard PairingStore.save(key) else {
            paired = PairingStore.exists
            show(.warning, text: "ペアリングを保存できなかったよ")
            return
        }
        paired = true
        keyUnreadable = false
        Defaults.peerLink = true
        peerGen += 1
        // 鍵が変わると照合値も変わるので、覚えた場所は作り直す。つながるまでは、この場所だけで探す
        Defaults.knownNetworks = []
        pausePeer()
        peerKey = key
        policy = NetworkPolicy(known: [], trial: currentNetwork)
        applyNetwork()
        if Defaults.guardMode { setGuard(true) }
        show(.note, text: "もう一方のMacにも同じコードを入れてね")
        refresh()
    }

    private func unpair() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "ペアリングを解除する？"
        alert.informativeText = "2台の知らせ合いが止まるよ。もう一度使うには、新しいコードでペアリングしてね。もう一方のMacでも解除してね。"
        alert.addButton(withTitle: "解除する")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard PairingStore.delete() else {
            show(.warning, text: "ペアリングを解除できなかったよ")
            return
        }
        paired = false
        keyUnreadable = false
        Defaults.peerLink = false
        stopPeer()
        policy = NetworkPolicy(known: [])
        Defaults.knownNetworks = []
        refresh()
    }

    private func setGuard(_ on: Bool) {
        Defaults.guardMode = on
        if on && !KeyGuard.hasAccessibilityPermission {
            KeyGuard.requestAccessibilityPermission()
        }
        keyGuard.setEnabled(on)
    }

    private func rename() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "このMacの名前"
        alert.informativeText = "もう一方のMacの表示に使うよ (例: 仕事用、自宅用)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = Defaults.macName
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Defaults.macName = name
        peer.myName = name
        broadcastState()
    }

    private static func openSettings(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// クロージャで動くメニュー項目
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, checked: Bool = false, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @MainActor @objc private func fire() { handler() }
}
