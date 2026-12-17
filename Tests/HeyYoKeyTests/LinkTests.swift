import CryptoKit
import XCTest
@testable import HeyYoKey

final class PairingCodeTests: XCTestCase {
    func testGeneratedCodesAreValidAndUnique() {
        let codes = (0..<500).map { _ in PairingCode.generate() }
        XCTAssertEqual(Set(codes).count, 500)
        for c in codes {
            XCTAssertEqual(c.count, 19)
            XCTAssertEqual(PairingCode.normalize(c), c.replacingOccurrences(of: "-", with: ""))
        }
    }

    func testForgivingInput() {
        let code = PairingCode.generate()
        let plain = PairingCode.normalize(code)
        XCTAssertEqual(PairingCode.normalize(" " + code.lowercased() + "\n"), plain)
        XCTAssertEqual(PairingCode.normalize(code.replacingOccurrences(of: "-", with: "")), plain)
        XCTAssertEqual(PairingCode.normalize(code.applyingTransform(.fullwidthToHalfwidth, reverse: true)!), plain)
        XCTAssertEqual(PairingCode.normalize(code.replacingOccurrences(of: "0", with: "O")
            .replacingOccurrences(of: "1", with: "l")), plain)
    }

    func testRejectsBadInput() {
        XCTAssertNil(PairingCode.normalize(""))
        XCTAssertNil(PairingCode.normalize("ABCD"))
        XCTAssertNil(PairingCode.normalize("あいうえおかきくけこさしすせそた"))
        // 1文字違いは、ほとんど (32分の31) 見つかる
        var caught = 0
        for _ in 0..<320 {
            var c = Array(PairingCode.normalize(PairingCode.generate())!)
            c[3] = c[3] == "7" ? "8" : "7"
            if PairingCode.normalize(String(c)) == nil { caught += 1 }
        }
        XCTAssertGreaterThan(caught, 280)
    }
}

final class SecureChannelTests: XCTestCase {
    private let key = PairingCode.key(from: PairingCode.normalize(PairingCode.generate())!)
    private func id(_ n: UInt8) -> Data { Data(repeating: n, count: 16) }

    private func linked() throws -> (SecureChannel, SecureChannel) {
        let c = SecureChannel(role: .client, pairingKey: key, instanceID: id(1))
        let s = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        let fromServer = try s.receive(c.start()).send
        XCTAssertFalse(s.isAuthenticated)
        let fromClient = try c.receive(fromServer).send
        XCTAssertTrue(c.isAuthenticated)
        XCTAssertTrue(try s.receive(fromClient).messages.isEmpty)
        XCTAssertTrue(s.isAuthenticated)
        return (c, s)
    }

    func testMessagesArriveInBothDirections() throws {
        let (c, s) = try linked()
        for i in 0..<50 {
            XCTAssertEqual(try s.receive(c.seal(Data("to \(i)".utf8))).messages, [Data("to \(i)".utf8)])
            XCTAssertEqual(try c.receive(s.seal(Data("back \(i)".utf8))).messages, [Data("back \(i)".utf8)])
        }
    }

    func testSplitAndJoinedDelivery() throws {
        let (c, s) = try linked()
        let bytes = try c.seal(Data("one".utf8)) + c.seal(Data("two".utf8))
        var got: [Data] = []
        for b in bytes { got += try s.receive(Data([b])).messages }
        XCTAssertEqual(got, [Data("one".utf8), Data("two".utf8)])
        let joined = try c.seal(Data("three".utf8)) + c.seal(Data("four".utf8))
        XCTAssertEqual(try s.receive(joined).messages.count, 2)
    }

    func testDifferentCodeIsRejectedOnBothSides() throws {
        let other = PairingCode.key(from: PairingCode.normalize(PairingCode.generate())!)
        let c = SecureChannel(role: .client, pairingKey: other, instanceID: id(1))
        let s = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        let reply = try s.receive(c.start()).send
        XCTAssertThrowsError(try c.receive(reply))
        XCTAssertFalse(c.isAuthenticated)
        XCTAssertThrowsError(try c.seal(Data("x".utf8)))
        // 相手の応答を無視して送りつけても、受ける側は認めない
        XCTAssertThrowsError(try s.receive(Data([1, 16]) + Data(repeating: 9, count: 272)))
        XCTAssertFalse(s.isAuthenticated)
    }

    func testReplayIsRejected() throws {
        let (c, s) = try linked()
        let m = try c.seal(Data("key".utf8))
        XCTAssertEqual(try s.receive(m).messages.count, 1)
        XCTAssertThrowsError(try s.receive(m))
    }

    func testReplayOfWholeRecordedSessionIsRejected() throws {
        let c = SecureChannel(role: .client, pairingKey: key, instanceID: id(1))
        let s = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        let first = c.start()
        let second = try c.receive(s.receive(first).send).send
        _ = try s.receive(second)
        let message = try c.seal(Data("key".utf8))
        // 録っておいた通信を、新しい接続へそのまま流す
        let fresh = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        _ = try fresh.receive(first)
        XCTAssertThrowsError(try fresh.receive(second + message))
        XCTAssertFalse(fresh.isAuthenticated)
    }

    func testDroppedOrReorderedMessagesAreRejected() throws {
        let (c, s) = try linked()
        _ = try c.seal(Data("lost".utf8))
        XCTAssertThrowsError(try s.receive(c.seal(Data("next".utf8))))
    }

    func testTamperingIsRejected() throws {
        for position in [2, 100, 273] {
            let (c, s) = try linked()
            var m = try c.seal(Data("state".utf8))
            m[position] ^= 1
            XCTAssertThrowsError(try s.receive(m), "byte \(position)")
        }
    }

    func testReflectionIsRejected() throws {
        let (c, _) = try linked()
        XCTAssertThrowsError(try c.receive(c.seal(Data("mine".utf8))))
        // 自分の接続を自分の受け口へ中継された場合
        let a = SecureChannel(role: .client, pairingKey: key, instanceID: id(1))
        let b = SecureChannel(role: .server, pairingKey: key, instanceID: id(1))
        XCTAssertThrowsError(try a.receive(b.receive(a.start()).send))
        XCTAssertFalse(a.isAuthenticated)
    }

    func testGarbageIsRejected() throws {
        let s = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        // 1.0.0 が送ってくる平文の JSON
        XCTAssertThrowsError(try s.receive(Data("{\"type\":\"key\",\"name\":\"x\"}\n".utf8)))
        let t = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        XCTAssertThrowsError(try t.receive(Data([0, 0])))
        // 弱い公開鍵 (全部0)
        let u = SecureChannel(role: .server, pairingKey: key, instanceID: id(2))
        XCTAssertThrowsError(try u.receive(Data([0, 32]) + Data(count: 32)))
    }

    func testNothingReadableAndSameLength() throws {
        let (c, _) = try linked()
        let key = try c.seal(JSONEncoder().encode(PeerMessage(type: "key", name: "SecretName", burst: true, blocked: false)))
        let mouse = try c.seal(JSONEncoder().encode(PeerMessage(type: "mouse", name: "SecretName")))
        XCTAssertEqual(key.count, mouse.count)
        XCTAssertNil(key.range(of: Data("SecretName".utf8)))
    }
}

final class NetworkTests: XCTestCase {
    private let home = "IPv4.Router=192.0.2.1;IPv4.RouterHardwareAddress=00:00:5e:00:53:01"
    private let cafe = "IPv4.Router=192.0.2.1;IPv4.RouterHardwareAddress=00:00:5e:00:53:02"
    private func service(_ name: String, _ sig: String?) -> [String: Any] {
        var d: [String: Any] = ["InterfaceName": name, "Router": "192.0.2.1"]
        d["NetworkSignature"] = sig
        return d
    }

    func testSignatures() {
        XCTAssertNil(NetworkWatcher.signatures(from: []))
        XCTAssertEqual(NetworkWatcher.signatures(from: [service("en0", home)]), [home])
        // VPN は無視する
        XCTAssertEqual(NetworkWatcher.signatures(from: [service("en0", home), service("utun4", nil)]), [home])
        XCTAssertNil(NetworkWatcher.signatures(from: [service("utun4", nil)]))
        // 見分けられない接続が混ざっていたら使わない
        XCTAssertNil(NetworkWatcher.signatures(from: [service("en0", home), service("en1", nil)]))
        XCTAssertNil(NetworkWatcher.signatures(from: [service("en0", "IPv4.Router=192.0.2.1")]))
    }

    func testFingerprintsHideAddressesAndDependOnKey() {
        let a = SymmetricKey(size: .bits256), b = SymmetricKey(size: .bits256)
        let one = NetworkWatcher.fingerprints([home], key: a)
        XCTAssertEqual(one, NetworkWatcher.fingerprints([home], key: a))
        XCTAssertNotEqual(one, NetworkWatcher.fingerprints([cafe], key: a))
        XCTAssertNotEqual(one, NetworkWatcher.fingerprints([home], key: b))
        XCTAssertFalse(one.first!.contains("192"))
        XCTAssertEqual(one.first!.count, 64)
    }

    func testPolicy() {
        var p = NetworkPolicy(known: ["home"])
        XCTAssertEqual(p.decide(["home"]), .allowed)
        XCTAssertEqual(p.decide(["office"]), .unknownNetwork)
        XCTAssertEqual(p.decide(["home", "office"]), .unknownNetwork)
        XCTAssertEqual(p.decide(nil), .undetermined)
        XCTAssertEqual(p.decide([]), .undetermined)
        // ペアリングした場所は、離れたら許可が消える。一瞬切れただけなら残る
        p = NetworkPolicy(known: [], trial: ["desk"])
        XCTAssertEqual(p.decide(["desk"]), .allowed)
        XCTAssertEqual(p.decide(nil), .undetermined)
        XCTAssertEqual(p.decide(["desk"]), .allowed)
        XCTAssertEqual(p.decide(["office"]), .unknownNetwork)
        XCTAssertEqual(p.decide(["desk"]), .unknownNetwork)
    }
}

final class PairingStoreTests: XCTestCase {
    /// ログインキーチェーンに一時的な項目を作るので、HEYYO_NET_TEST=1 のときだけ動かす
    func testSaveLoadDelete() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEYYO_NET_TEST"] == "1")
        let original = PairingStore.service
        PairingStore.service = "com.heyyo.heyyokey.test"
        defer { PairingStore.delete(); PairingStore.service = original }
        func bytes(_ k: SymmetricKey?) -> Data? { k?.withUnsafeBytes { Data($0) } }
        let first = SymmetricKey(size: .bits256), second = SymmetricKey(size: .bits256)
        XCTAssertTrue(PairingStore.delete())
        XCTAssertFalse(PairingStore.exists)
        XCTAssertTrue(PairingStore.save(first))
        XCTAssertTrue(PairingStore.exists)
        XCTAssertEqual(bytes(PairingStore.load()), bytes(first))
        XCTAssertTrue(PairingStore.save(second))
        XCTAssertEqual(bytes(PairingStore.load()), bytes(second))
        XCTAssertTrue(PairingStore.delete())
        XCTAssertNil(PairingStore.load())
    }
}

/// 実際にローカルネットワークへ出るので、HEYYO_NET_TEST=1 のときだけ動かす
@MainActor
final class PeerLinkNetworkTests: XCTestCase {
    private let type = "_hyktest._tcp"
    private func newKey() -> SymmetricKey { PairingCode.key(from: PairingCode.normalize(PairingCode.generate())!) }

    private func wait(_ seconds: Double, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return done()
    }

    func testPairedMacsLinkHideAndRecover() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEYYO_NET_TEST"] == "1")
        let key = newKey()
        let a = PeerLink(name: "A", serviceType: type), b = PeerLink(name: "B", serviceType: type)
        var got: [String] = []
        b.onMessage = { got.append("\($0.name):\($0.type)") }
        a.start(key: key); b.start(key: key)
        let linked = await wait(15) { a.connectedCount == 1 && b.connectedCount == 1 }
        XCTAssertTrue(linked)
        a.broadcast(PeerMessage(type: "key", name: "A"))
        let arrived = await wait(3) { got.contains("A:key") }
        XCTAssertTrue(arrived, "\(got)")
        let hidden = await wait(12) { !a.isAdvertising && !b.isAdvertising }
        XCTAssertTrue(hidden)
        // 公開を止めた後も届く
        a.broadcast(PeerMessage(type: "mouse", name: "A"))
        let still = await wait(3) { got.contains("A:mouse") }
        XCTAssertTrue(still)
        // 片方を再起動しても、つながり直す
        b.stop()
        let dropped = await wait(12) { a.connectedCount == 0 && a.isAdvertising }
        XCTAssertTrue(dropped)
        b.start(key: key)
        let again = await wait(20) { a.connectedCount == 1 && b.connectedCount == 1 }
        XCTAssertTrue(again)
        a.stop(); b.stop()
    }

    /// 家の Mac が待機に入ったあとで、もう1台が帰ってきたとき
    func testWaitingMacStopsAdvertisingButStillLinksLater() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEYYO_NET_TEST"] == "1")
        let key = newKey()
        let home = PeerLink(name: "Home", serviceType: type, searchWindow: 2)
        let laptop = PeerLink(name: "Laptop", serviceType: type)
        home.start(key: key)
        XCTAssertTrue(home.isAdvertising)
        let waiting = await wait(12) { home.isWaiting && !home.isAdvertising }
        XCTAssertTrue(waiting)
        laptop.start(key: key)
        let linked = await wait(20) { home.connectedCount == 1 && laptop.connectedCount == 1 }
        XCTAssertTrue(linked)
        // 出かけて、また帰ってくる
        laptop.stop()
        let waitingAgain = await wait(20) { home.isWaiting }
        XCTAssertTrue(waitingAgain)
        laptop.start(key: key)
        let back = await wait(20) { home.connectedCount == 1 && laptop.connectedCount == 1 }
        XCTAssertTrue(back)
        home.stop(); laptop.stop()
        XCTAssertFalse(home.isAdvertising || home.isRunning)
    }

    func testDifferentCodesNeverLink() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEYYO_NET_TEST"] == "1")
        let a = PeerLink(name: "A", serviceType: type), b = PeerLink(name: "B", serviceType: type)
        var got = 0
        a.onMessage = { _ in got += 1 }
        b.onMessage = { _ in got += 1 }
        a.start(key: newKey()); b.start(key: newKey())
        let noticed = await wait(15) { a.sawMismatch && b.sawMismatch }
        XCTAssertTrue(noticed)
        a.broadcast(PeerMessage(type: "key", name: "A"))
        _ = await wait(2) { false }
        XCTAssertEqual(a.connectedCount + b.connectedCount + got, 0)
        a.stop(); b.stop()
    }
}
