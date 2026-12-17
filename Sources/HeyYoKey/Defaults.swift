import Foundation

/// UserDefaults に保存する設定
enum Defaults {
    private static var d: UserDefaults { .standard }

    static var macName: String {
        get { d.string(forKey: "macName") ?? Host.current().localizedName ?? "このMac" }
        set { d.set(newValue, forKey: "macName") }
    }
    /// 登録したキーボード ("vendorID:productID")。空なら製品名で自動判別
    static var targetKeys: [String] {
        get { d.stringArray(forKey: "targetKeys") ?? [] }
        set { d.set(newValue, forKey: "targetKeys") }
    }
    /// これだけ操作が無かったら「打ち始め」とみなす秒数
    static var idleSeconds: Double {
        get { let v = d.double(forKey: "idleSeconds"); return v > 0 ? v : 15 }
        set { d.set(newValue, forKey: "idleSeconds") }
    }
    /// もう一方のMacと同じネットワークで知らせ合うか。ペアリングするまでは通信しない
    static var peerLink: Bool { get { bool("peerLink", false) } set { d.set(newValue, forKey: "peerLink") } }
    /// 相手を探してよいネットワークの照合値 (NetworkWatcher.fingerprints)
    static var knownNetworks: Set<String> {
        get { Set(d.stringArray(forKey: "knownNetworks") ?? []) }
        set { d.set(newValue.sorted(), forKey: "knownNetworks") }
    }
    static var sound: Bool { get { bool("sound", true) } set { d.set(newValue, forKey: "sound") } }
    /// 「ヘイヨー」の音量 (0〜1)。0 なら鳴らさない
    static var heyYoVolume: Double {
        get { (d.object(forKey: "heyYoVolume") as? Double).map { min(max($0, 0), 1) } ?? 1 }
        set { d.set(newValue, forKey: "heyYoVolume") }
    }
    static var popOnTyping: Bool { get { bool("popOnTyping", false) } set { d.set(newValue, forKey: "popOnTyping") } }
    static var mouseWarning: Bool { get { bool("mouseWarning", true) } set { d.set(newValue, forKey: "mouseWarning") } }
    static var guardMode: Bool { get { bool("guardMode", false) } set { d.set(newValue, forKey: "guardMode") } }

    private static func bool(_ key: String, _ def: Bool) -> Bool {
        d.object(forKey: key) as? Bool ?? def
    }
}
