import CryptoKit
import Foundation
import SystemConfiguration

/// いまつながっているネットワークを、ルーターのアドレスと機器番号 (MAC アドレス) で見分ける。
/// Wi-Fi の名前は使わないので、位置情報の許可は要らない。
@MainActor
final class NetworkWatcher {
    var onChange: (@MainActor () -> Void)?
    /// 見分けるための文字列。つながっていない・まだ分からないときは nil。外へ出したり保存したりしない
    private(set) var signatures: Set<String>?
    private var store: SCDynamicStore?
    private static let pattern = "State:/Network/Service/[^/]+/IPv4"

    func start() {
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                            retain: nil, release: nil, copyDescription: nil)
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info else { return }
            let watcher = Unmanaged<NetworkWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.reload() }
        }
        guard let s = SCDynamicStoreCreate(nil, "HeyYoKey" as CFString, callback, &context) else { return }
        store = s
        SCDynamicStoreSetNotificationKeys(s, nil, [Self.pattern] as CFArray)
        SCDynamicStoreSetDispatchQueue(s, .main)
        reload()
    }

    private func reload() {
        guard let store else { return }
        let all = SCDynamicStoreCopyMultiple(store, nil, [Self.pattern] as CFArray) as? [String: [String: Any]]
        let new = Self.signatures(from: all.map { Array($0.values) } ?? [])
        guard new != signatures else { return }
        signatures = new
        onChange?()
    }

    /// Wi-Fi と有線だけを見る (VPN などは除く)。1つでも見分けられない接続があれば、安全な側に倒して nil
    nonisolated static func signatures(from services: [[String: Any]]) -> Set<String>? {
        var out = Set<String>()
        for s in services {
            guard let name = s["InterfaceName"] as? String, name.hasPrefix("en"), s["Router"] != nil else { continue }
            guard let sig = s["NetworkSignature"] as? String, sig.contains("RouterHardwareAddress=") else { return nil }
            out.insert(sig)
        }
        return out.isEmpty ? nil : out
    }

    /// 保存用の照合値。ペアリングの鍵がないと、元のアドレスを総当たりでも確かめられない
    nonisolated static func fingerprints(_ signatures: Set<String>, key: SymmetricKey) -> Set<String> {
        Set(signatures.map { sig in
            HMAC<SHA256>.authenticationCode(for: Data("network:\(sig)".utf8), using: key)
                .map { String(format: "%02x", $0) }.joined()
        })
    }
}

/// どのネットワークで相手を探してよいか
struct NetworkPolicy {
    enum Decision: Equatable { case allowed, unknownNetwork, undetermined }

    /// 覚えたネットワーク
    var known: Set<String>
    /// ペアリングの操作をした場所。つながるまでの間だけ許す
    var trial: Set<String>?

    /// 同時につながっているネットワークが全部分かっているときだけ許す
    mutating func decide(_ current: Set<String>?) -> Decision {
        guard let current, !current.isEmpty else { return .undetermined }
        if let trial, trial != current { self.trial = nil }
        return current.isSubset(of: known) || current == trial ? .allowed : .unknownNetwork
    }
}
