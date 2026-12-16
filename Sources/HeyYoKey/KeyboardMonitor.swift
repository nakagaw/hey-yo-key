import Foundation
import IOKit
import IOKit.hid

struct KeyboardInfo: Equatable {
    let vendorID: Int
    let productID: Int
    let product: String
    let transport: String
    var id: String { "\(vendorID):\(productID)" }
    var isBluetooth: Bool { transport.lowercased().contains("bluetooth") }
}

/// IOHIDManager でキーボードの抜き差しとキー入力を見張る。
/// キー入力は「どのキーボードから来たか」まで分かる (要: 入力監視の権限)。
@MainActor
final class KeyboardMonitor {
    var onKeyDown: (@MainActor (KeyboardInfo) -> Void)?
    var onDevicesChanged: (@MainActor () -> Void)?
    /// NuPhy のレシーバーが「別の接続先へ切り替わった」ときの信号を出した
    var onSwitchAway: (@MainActor () -> Void)?

    /// レシーバーの全インターフェース (マウス用なども含む) の生レポートを見るためのもう1つの manager
    private var reportManager: IOHIDManager?
    private var reportBuffers: [ObjectIdentifier: UnsafeMutablePointer<UInt8>] = [:]
    private var reportOpen = false
    private var lastZeroMouse = Date.distantPast
    private var lastZeroLong = Date.distantPast
    private var lastSwitchSignal = Date.distantPast

    private var manager: IOHIDManager?
    private var devices: [ObjectIdentifier: (device: IOHIDDevice, info: KeyboardInfo)] = [:]
    private(set) var isOpen = false

    /// 今つながっているキーボード (同じ機種の複数インターフェースはまとめる)
    var keyboards: [KeyboardInfo] {
        var seen = Set<String>()
        var out: [KeyboardInfo] = []
        for (_, v) in devices where !seen.contains(v.info.id) {
            seen.insert(v.info.id)
            out.append(v.info)
        }
        return out.sorted { $0.product < $1.product }
    }

    static var hasInputMonitoringPermission: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    static func requestInputMonitoringPermission() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    func start() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard,
        ]
        IOHIDManagerSetDeviceMatching(m, match as CFDictionary)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.deviceAdded(device) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.deviceRemoved(device) }
        }, ctx)
        IOHIDManagerRegisterInputValueCallback(m, { ctx, _, _, value in
            guard let ctx else { return }
            let element = IOHIDValueGetElement(value)
            guard IOHIDElementGetUsagePage(element) == UInt32(kHIDPage_KeyboardOrKeypad) else { return }
            let usage = IOHIDElementGetUsage(element)
            // 0x04...0xE7 が実際のキー (a〜z, 数字, 修飾キーなど)
            guard usage >= 0x04, usage <= 0xE7 else { return }
            guard IOHIDValueGetIntegerValue(value) == 1 else { return } // 押した瞬間だけ
            let device: IOHIDDevice? = IOHIDElementGetDevice(element)
            guard let device else { return }
            let me = Unmanaged<KeyboardMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.keyDown(device) }
        }, ctx)

        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = m
        startReportWatcher()
        open()
    }

    /// 切り替え信号の検出。
    /// Fn+数字で別のMacへ切り替えた瞬間、レシーバーはキーが何も押されていないのに
    /// 「マウス用 (report id 2, 6バイト)」と「19バイト」の空レポートをほぼ同時に送ってくる。
    /// 普通にキーを離したときは 8バイトの空レポートだけなので区別できる。
    private func startReportWatcher() {
        let rm = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(rm, [kIOHIDVendorIDKey: Self.nuphyVendorID] as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(rm, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.attachReportCallback(device) }
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(rm, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.detachReportCallback(device) }
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(rm, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        reportManager = rm
    }

    static let nuphyVendorID = 0x19f5
    private static let reportSize = 256

    private func attachReportCallback(_ device: IOHIDDevice) {
        let id = ObjectIdentifier(device)
        guard reportBuffers[id] == nil else { return }
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.reportSize)
        reportBuffers[id] = buf
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buf, Self.reportSize, { ctx, _, _, _, reportID, report, length in
            guard let ctx else { return }
            let len = Int(length)
            // 先頭がレポートIDのときはそれを除いて、全部 0 か
            let from = reportID != 0 ? 1 : 0
            var zero = true
            if len > from {
                for i in from..<len where report[i] != 0 { zero = false; break }
            }
            guard zero else { return }
            let me = Unmanaged<KeyboardMonitor>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { me.zeroReport(id: Int(reportID), length: len) }
        }, ctx)
    }

    private func detachReportCallback(_ device: IOHIDDevice) {
        let id = ObjectIdentifier(device)
        if let buf = reportBuffers.removeValue(forKey: id) {
            IOHIDDeviceRegisterInputReportCallback(device, buf, Self.reportSize, nil, nil)
            buf.deallocate()
        }
    }

    private func zeroReport(id: Int, length: Int) {
        let now = Date()
        if id == 2 && length == 6 {
            lastZeroMouse = now
        } else if length == 19 {
            lastZeroLong = now
        } else {
            return
        }
        if abs(lastZeroMouse.timeIntervalSince(lastZeroLong)) < 0.2,
           now.timeIntervalSince(lastSwitchSignal) > 2 {
            lastSwitchSignal = now
            onSwitchAway?()
        }
    }

    /// 権限が後から付いたとき用に、開けていなければ開き直す
    func open() {
        if let m = manager, !isOpen {
            let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
            isOpen = (r == kIOReturnSuccess)
            if !isOpen { NSLog("HeyYoKey: IOHIDManagerOpen failed: 0x%x", r) }
        }
        if let rm = reportManager, !reportOpen {
            reportOpen = IOHIDManagerOpen(rm, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess
        }
    }

    /// 一度閉じて開き直す (失敗した open のあとは、閉じないと次の open が効かない)
    func reopen() {
        if let m = manager { IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone)) }
        if let rm = reportManager { IOHIDManagerClose(rm, IOOptionBits(kIOHIDOptionsTypeNone)) }
        isOpen = false
        reportOpen = false
        open()
    }

    private func deviceAdded(_ device: IOHIDDevice) {
        devices[ObjectIdentifier(device)] = (device, Self.info(of: device))
        onDevicesChanged?()
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        devices[ObjectIdentifier(device)] = nil
        onDevicesChanged?()
    }

    private func keyDown(_ device: IOHIDDevice) {
        let info = devices[ObjectIdentifier(device)]?.info ?? Self.info(of: device)
        onKeyDown?(info)
    }

    private static func info(of d: IOHIDDevice) -> KeyboardInfo {
        func num(_ key: String) -> Int {
            (IOHIDDeviceGetProperty(d, key as CFString) as? NSNumber)?.intValue ?? 0
        }
        func str(_ key: String) -> String? {
            IOHIDDeviceGetProperty(d, key as CFString) as? String
        }
        return KeyboardInfo(
            vendorID: num(kIOHIDVendorIDKey),
            productID: num(kIOHIDProductIDKey),
            product: str(kIOHIDProductKey) ?? "名前のないキーボード",
            transport: str(kIOHIDTransportKey) ?? ""
        )
    }
}
