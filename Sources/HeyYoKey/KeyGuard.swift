import AppKit
import CoreGraphics

/// 誤爆ガード (任意機能)。
/// 「ユーザーはもう一方のMacを見ている」と判断したとき、打ち始めのキー入力をこのMacで止める。
/// このMacのマウス/トラックパッドを触るか、4秒キーが止まると解除される。
/// 要: アクセシビリティの権限
@MainActor
final class KeyGuard {
    /// 打ち始めのキーで呼ばれる。true を返すと止める
    var shouldBlock: (@MainActor () -> Bool)?
    var onBlocked: (@MainActor () -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private(set) var locked = false
    private var lastKeyAt = Date.distantPast

    static var hasAccessibilityPermission: Bool { AXIsProcessTrusted() }

    static func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    var isRunning: Bool { tap != nil }

    func setEnabled(_ on: Bool) {
        if on { start() } else { stop() }
    }

    func unlock() { locked = false }

    private func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<KeyGuard>.fromOpaque(refcon).takeUnretainedValue()
                let pass = MainActor.assumeIsolated { me.handle(type: type) }
                return pass ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: ref
        ) else {
            NSLog("HeyYoKey: event tap を作れません (アクセシビリティ権限が必要)")
            return
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        source = src
    }

    private func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        locked = false
    }

    private func handle(type: CGEventType) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        let now = Date()
        let gap = now.timeIntervalSince(lastKeyAt)
        lastKeyAt = now
        if locked {
            if gap > 4 { locked = false } else { onBlocked?(); return false }
        }
        if gap >= Defaults.idleSeconds, shouldBlock?() == true {
            locked = true
            onBlocked?()
            return false
        }
        return true
    }
}
