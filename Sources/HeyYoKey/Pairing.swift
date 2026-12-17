import CryptoKit
import Foundation
import Security

/// 2台で共有するペアリングコード。
/// 紛らわしい文字 (I L O U) を除いた32種類から15文字を乱数で選び (75ビット)、最後に打ち間違い検出用の1文字を足す。
enum PairingCode {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let randomLength = 15

    static func generate() -> String {
        // SystemRandomNumberGenerator は暗号に使える乱数
        let body = String((0..<randomLength).map { _ in alphabet.randomElement()! })
        return format(body + String(checkCharacter(body)))
    }

    /// 入力を正規化する。コードとして正しくなければ nil
    static func normalize(_ input: String) -> String? {
        let half = input.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? input
        var out = ""
        for ch in half.uppercased() {
            switch ch {
            case "O": out.append("0")
            case "I", "L": out.append("1")
            case "-", "ー", "ｰ", "−", "‐", " ", "\n", "\t", "\r": continue
            default:
                guard alphabet.contains(ch) else { return nil }
                out.append(ch)
            }
        }
        guard out.count == randomLength + 1, out.last == checkCharacter(String(out.dropLast())) else { return nil }
        return out
    }

    /// コードから共有鍵を作る。コードは normalize 済みであること
    static func key(from normalized: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(normalized.utf8)),
            salt: Data("HeyYoKey pairing v1".utf8), info: Data("master".utf8), outputByteCount: 32)
    }

    private static func format(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { String(s.dropFirst($0).prefix(4)) }.joined(separator: "-")
    }

    private static func checkCharacter(_ body: String) -> Character {
        let first = SHA256.hash(data: Data("check:\(body)".utf8)).first { _ in true }!
        return alphabet[Int(first) % alphabet.count]
    }
}

/// 共有鍵をログインキーチェーンに保存する
enum PairingStore {
    /// テストでは別の名前に差し替える
    nonisolated(unsafe) static var service = "com.heyyo.heyyokey.pairing"

    private static var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "shared-key",
        ]
    }

    /// 中身は読まずに、あるかどうかだけ調べる (確認ダイアログは出ない)
    static var exists: Bool {
        SecItemCopyMatching(base as CFDictionary, nil) == errSecSuccess
    }

    /// アプリを入れ替えた後は、macOS が使ってよいか聞いてくることがある。その間は戻らないので、メインスレッドで呼ばない
    static func load() -> SymmetricKey? {
        var q = base
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, data.count == 32 else { return nil }
        return SymmetricKey(data: data)
    }

    static func save(_ key: SymmetricKey) -> Bool {
        guard delete() else { return false }
        var q = base
        q[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        q[kSecAttrLabel as String] = "Hey Yo Key ペアリング"
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func delete() -> Bool {
        let status = SecItemDelete(base as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
