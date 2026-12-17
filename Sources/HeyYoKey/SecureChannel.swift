import CryptoKit
import Foundation

/// 1本の接続を暗号化する。ネットワークには触らず、届いたバイト列と送るバイト列だけを扱う。
///
/// - 接続のたびに両側が使い捨ての X25519 鍵を作り、その共有秘密とペアリングの鍵の両方から通信用の鍵を作る。
///   ペアリングの鍵を知らない相手とは鍵が合わない。録音された通信は、あとで鍵が漏れても読めない。
/// - 鍵は接続ごと・向きごとに違い、通し番号を nonce に使う。再送・欠落・並べ替え・改ざんは復号に失敗し、接続を切る。
/// - 中身の長さはそろえて、外から種類を見分けにくくする。
///
/// 流れ: 接続した側が公開鍵を送る → 受けた側が公開鍵と暗号化した名乗りを返す → 接続した側が暗号化した名乗りを送る
final class SecureChannel {
    enum Role { case client, server }
    enum Failure: Error { case badFrame, authentication, talkingToSelf, notReady, tooLong }

    struct Output {
        var send = Data()
        var messages: [Data] = []
    }

    private static let label = Data("HeyYoKey link v2".utf8)
    private static let padBlock = 256
    private static let maxFrame = 4096

    /// 相手がペアリングの鍵を持っていると確かめられたか
    private(set) var isAuthenticated = false

    private let role: Role
    private let pairingKey: SymmetricKey
    private let instanceID: Data
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0
    private var buffer = Data()

    /// instanceID は起動ごとの乱数 (16バイト)。中継されて自分自身とつながるのを防ぐ
    init(role: Role, pairingKey: SymmetricKey, instanceID: Data) {
        self.role = role
        self.pairingKey = pairingKey
        self.instanceID = instanceID
    }

    /// 接続した側が最初に送る
    func start() -> Data { Self.frame(ephemeral.publicKey.rawRepresentation) }

    /// 届いたバイト列を処理する。例外が出たら接続を切ること
    func receive(_ data: Data) throws -> Output {
        buffer.append(data)
        var out = Output()
        while buffer.count >= 2 {
            let b = buffer.startIndex
            let length = Int(buffer[b]) << 8 | Int(buffer[b + 1])
            guard length > 0, length <= Self.maxFrame else { throw Failure.badFrame }
            guard buffer.count >= 2 + length else { break }
            let body = Data(buffer[(b + 2)..<(b + 2 + length)])
            buffer = Data(buffer[(b + 2 + length)...])
            try handle(body, &out)
        }
        return out
    }

    func seal(_ message: Data) throws -> Data {
        guard isAuthenticated else { throw Failure.notReady }
        return try sealFrame(message)
    }

    // MARK: -

    private func handle(_ body: Data, _ out: inout Output) throws {
        guard receiveKey != nil else {
            try deriveKeys(peerPublic: body)
            if role == .server {
                out.send.append(Self.frame(ephemeral.publicKey.rawRepresentation))
                out.send.append(try sealFrame(instanceID))
            }
            return
        }
        let plain = try open(body)
        if isAuthenticated {
            out.messages.append(plain)
            return
        }
        // 最初の暗号文は相手の名乗り。復号できた時点で、相手は同じペアリングの鍵を持っている
        guard plain != instanceID else { throw Failure.talkingToSelf }
        guard plain.count == instanceID.count else { throw Failure.badFrame }
        isAuthenticated = true
        if role == .client { out.send.append(try sealFrame(instanceID)) }
    }

    private func deriveKeys(peerPublic: Data) throws {
        guard peerPublic.count == 32 else { throw Failure.badFrame }
        let mine = ephemeral.publicKey.rawRepresentation
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peerPublic))
        var ikm = shared.withUnsafeBytes { Data($0) }
        pairingKey.withUnsafeBytes { ikm.append(contentsOf: $0) }
        let (clientPub, serverPub) = role == .client ? (mine, peerPublic) : (peerPublic, mine)
        let salt = Data(SHA256.hash(data: Self.label + clientPub + serverPub))
        func key(_ direction: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                                   info: Self.label + Data(direction.utf8), outputByteCount: 32)
        }
        let (c2s, s2c) = (key("client to server"), key("server to client"))
        sendKey = role == .client ? c2s : s2c
        receiveKey = role == .client ? s2c : c2s
    }

    private func sealFrame(_ message: Data) throws -> Data {
        guard let sendKey else { throw Failure.notReady }
        // [長さ2バイト][中身][0埋め] を padBlock の倍数にそろえる
        let total = (message.count + 2 + Self.padBlock - 1) / Self.padBlock * Self.padBlock
        guard total + 16 <= Self.maxFrame else { throw Failure.tooLong }
        var plain = Data([UInt8(message.count >> 8), UInt8(message.count & 0xff)]) + message
        plain.append(Data(count: total - plain.count))
        let box = try ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sendCounter), authenticating: Self.label)
        sendCounter += 1
        return Self.frame(box.ciphertext + box.tag)
    }

    private func open(_ body: Data) throws -> Data {
        guard let receiveKey, body.count >= 16 + Self.padBlock else { throw Failure.authentication }
        let plain: Data
        do {
            let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(receiveCounter),
                                               ciphertext: body.dropLast(16), tag: body.suffix(16))
            plain = try ChaChaPoly.open(box, using: receiveKey, authenticating: Self.label)
        } catch {
            throw Failure.authentication
        }
        receiveCounter += 1
        let length = Int(plain[plain.startIndex]) << 8 | Int(plain[plain.startIndex + 1])
        guard length <= plain.count - 2 else { throw Failure.badFrame }
        return Data(plain.dropFirst(2).prefix(length))
    }

    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }

    private static func frame(_ body: Data) -> Data {
        Data([UInt8(body.count >> 8), UInt8(body.count & 0xff)]) + body
    }
}
