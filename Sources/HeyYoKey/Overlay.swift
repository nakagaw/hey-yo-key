import AppKit

/// キーキャップに合わせた色
enum Palette {
    /// このMac (ミント)
    static let here = NSColor(srgbRed: 0x7E / 255, green: 0xD6 / 255, blue: 0xBF / 255, alpha: 1)
    /// もう一方のMac (サーモン)
    static let elsewhere = NSColor(srgbRed: 0xFF / 255, green: 0x7E / 255, blue: 0x59 / 255, alpha: 1)
}

/// YOSHIO がメニューバーのキーキャップから飛び出す場面
enum PopScene {
    case typing   // このMacで打ち始めた
    case back     // このMacに戻ってきた
    case away     // もう一方のMacへ切り替えた
    case warning  // 見てる画面と違う方につながってる
    case note     // 登録などの案内

    var imageName: String {
        switch self {
        case .typing, .back, .note: "29"
        case .away: "22"
        case .warning: "05"
        }
    }
    var color: NSColor {
        switch self {
        case .typing, .back, .note: Palette.here
        case .away, .warning: Palette.elsewhere
        }
    }
    /// 絵の横幅
    var size: CGFloat {
        switch self {
        case .typing: 96
        case .back, .away, .note: 140
        case .warning: 200
        }
    }
    /// 引っ込み始めるまでの秒数
    var hold: TimeInterval {
        switch self {
        case .typing: 0.8
        case .back, .away: 1.1
        case .warning: 2.2
        case .note: 2.5
        }
    }
    /// 丸の中での絵の位置の補正 (横幅 370 の元絵でのピクセル数)。shift は右へ、raise は上へ
    var offset: (shift: CGFloat, raise: CGFloat) {
        switch self {
        case .typing, .back, .note: (4, -34)
        case .away: (4, -4)
        case .warning: (26, -22)
        }
    }
}

/// メニューバーのキーキャップから YOSHIO を飛び出させる表示。クリックは素通しする
@MainActor
final class Overlay {
    private var panel: NSPanel?
    private var generation = 0
    private var showing: PopScene?

    static var imageFolder: URL? = Bundle.main.resourceURL?.appendingPathComponent("yoshio")

    func pop(_ scene: PopScene, text: String? = nil, from key: NSView?) {
        // 警告の途中で小さい表示に差し替えない
        if showing == .warning, scene == .typing { return }

        let (screen, keyX) = Self.origin(of: key)
        let area = screen.visibleFrame
        let stage = Self.makeStage(scene, text: text, scale: screen.backingScaleFactor, maxWidth: area.width - 40,
                                   keyX: keyX - area.minX, areaWidth: area.width)
        let frame = NSRect(x: area.minX + stage.x, y: area.maxY - stage.size.height,
                           width: stage.size.width, height: stage.size.height)

        let p = panel ?? Self.makePanel()
        panel = p
        p.setFrame(frame, display: false)
        let view = NSView(frame: NSRect(origin: .zero, size: stage.size))
        view.layer = stage.root
        view.wantsLayer = true
        p.contentView = view
        p.orderFrontRegardless()

        generation += 1
        let gen = generation
        showing = scene
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if calm {
            fade(stage.actor, from: 0, to: 1)
        } else {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            spring.fromValue = 0.05
            spring.toValue = 1
            spring.mass = 1
            spring.stiffness = 260
            spring.damping = 17
            spring.duration = spring.settlingDuration
            stage.actor.add(spring, forKey: "in")
        }

        after(scene.hold) { [weak self] in
            guard let self, self.generation == gen else { return }
            if calm {
                self.fade(stage.actor, from: 1, to: 0)
            } else {
                self.leave(stage.actor)
            }
            self.after(0.22) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.panel?.orderOut(nil)
                self.showing = nil
            }
        }
    }

    // MARK: - 動き

    /// キーキャップに吸い込まれる
    private func leave(_ actor: CALayer) {
        let a = CABasicAnimation(keyPath: "transform.scale")
        a.fromValue = 1
        a.toValue = 0.02
        a.duration = 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        actor.add(a, forKey: "out")
    }

    private func fade(_ actor: CALayer, from: Float, to: Float) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = 0.2
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        actor.add(a, forKey: "fade")
    }

    private func after(_ seconds: TimeInterval, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { body() }
        }
    }

    // MARK: - 画面

    /// どの画面の、どの x 座標から出すか。
    /// メニューバーは各画面にあるので、マウスのある画面の、右端から同じ距離の場所に合わせる
    private static func origin(of key: NSView?) -> (NSScreen, CGFloat) {
        let loc = NSEvent.mouseLocation
        let fallback = NSScreen.main ?? NSScreen.screens[0]
        let looking = NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) } ?? fallback
        guard let key, let window = key.window, let home = window.screen else {
            return (looking, looking.visibleFrame.maxX - 200)
        }
        let x = window.convertToScreen(key.convert(key.bounds, to: nil)).midX
        guard NSScreen.screensHaveSeparateSpaces else { return (home, x) }
        return (looking, looking.frame.maxX - (home.frame.maxX - x))
    }

    private static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.canHide = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return p
    }

    // MARK: - 絵の組み立て

    struct Stage {
        let root: CALayer
        let actor: CALayer
        let size: CGSize
        /// 画面の左端から、この表示の左端まで
        let x: CGFloat
    }

    /// キーキャップを指すしっぽ付きの色の丸 + 白黒の絵 + (あれば) 下に文字
    static func makeStage(_ scene: PopScene, text: String?, scale: CGFloat, maxWidth: CGFloat,
                          keyX: CGFloat, areaWidth: CGFloat) -> Stage {
        let s = scene.size
        let d = s * 1.2
        let tail = s * 0.1
        let label = text.map { labelImage($0, maxWidth: maxWidth) }
        // 弾んで少し大きくなる分の余白も取る
        let width = max(d, label?.size.width ?? 0) * 1.2
        let overlap: CGFloat = 14
        let body = tail + d + (label.map { $0.size.height - overlap } ?? 0)
        let height = body * 1.2
        let inset = (width - max(d, label?.size.width ?? 0)) / 2 - 8
        let x = max(-inset, min(keyX - width / 2, areaWidth - width + inset))
        // しっぽの先はいつもキーキャップ。丸と文字は画面の端からはみ出さない所まで寄せる
        let tipX = keyX - x
        func fit(_ center: CGFloat, _ w: CGFloat) -> CGFloat {
            max(8 - x + w / 2, min(center, areaWidth - 8 - x - w / 2))
        }
        let cx = fit(tipX, d)

        let root = CALayer()
        root.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let actor = CALayer()
        actor.bounds = root.bounds
        actor.anchorPoint = CGPoint(x: tipX / width, y: 1)
        actor.position = CGPoint(x: tipX, y: height)
        root.addSublayer(actor)

        let discRect = CGRect(x: cx - d / 2, y: height - tail - d, width: d, height: d)
        let shape = CGMutablePath()
        shape.addEllipse(in: discRect)
        let r = d / 2
        let half = s * 0.11
        let lean = max(-r * 0.5, min(tipX - cx, r * 0.5))
        let rootY = discRect.midY + (r * r - (abs(lean) + half) * (abs(lean) + half)).squareRoot() - 1
        // 丸と同じ向きに描く (逆だと重なりが抜ける)
        shape.move(to: CGPoint(x: cx + lean + half, y: rootY))
        shape.addLine(to: CGPoint(x: tipX, y: height - 1))
        shape.addLine(to: CGPoint(x: cx + lean - half, y: rootY))
        shape.closeSubpath()
        let balloon = CAShapeLayer()
        balloon.path = shape
        balloon.fillColor = scene.color.cgColor
        balloon.contentsScale = scale
        actor.addSublayer(balloon)

        if let url = imageFolder?.appendingPathComponent(scene.imageName + ".png"),
           let image = NSImage(contentsOf: url) {
            let unit = s / 370
            let window = CALayer()
            window.frame = discRect
            window.cornerRadius = d / 2
            window.masksToBounds = true
            let art = CALayer()
            art.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            art.contentsGravity = .resizeAspect
            art.contentsScale = scale
            art.minificationFilter = .trilinear
            let h = 320 * unit
            art.frame = CGRect(x: (d - s) / 2 + scene.offset.shift * unit, y: (d - h) / 2 + scene.offset.raise * unit,
                               width: s, height: h)
            window.addSublayer(art)
            actor.addSublayer(window)
        }

        if let label {
            let b = CALayer()
            b.contents = label.layerContents(forContentsScale: scale)
            b.contentsScale = scale
            let lw = label.size.width
            b.frame = CGRect(x: fit(cx, lw) - lw / 2, y: discRect.minY + overlap - label.size.height,
                             width: lw, height: label.size.height)
            actor.addSublayer(b)
        }
        return Stage(root: root, actor: actor, size: CGSize(width: width, height: height), x: x)
    }

    /// 絵の線に合わせた、白地に黒い線の文字札
    private static func labelImage(_ text: String, maxWidth: CGFloat) -> NSImage {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let str = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .bold),
            .foregroundColor: NSColor.black,
            .paragraphStyle: style,
        ])
        let t = str.size()
        let w = min(ceil(t.width) + 34, maxWidth)
        let h = ceil(t.height) + 16
        return NSImage(size: NSSize(width: w, height: h), flipped: false) { rect in
            let r = rect.insetBy(dx: 1.5, dy: 1.5)
            let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            NSColor.white.setFill()
            path.fill()
            path.lineWidth = 2.5
            NSColor.black.setStroke()
            path.stroke()
            str.draw(in: NSRect(x: 15, y: (h - t.height) / 2, width: w - 30, height: ceil(t.height)))
            return true
        }
    }
}

/// メニューバーに出すキーキャップ1個。color が nil なら枠だけ
enum KeycapIcon {
    static func image(color: NSColor?, pressed: Bool = false, description: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 17), flipped: false) { rect in
            let base = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            let top = NSBezierPath(roundedRect: NSRect(x: 4, y: pressed ? 3.5 : 5.5, width: 11, height: 8.5), xRadius: 2.5, yRadius: 2.5)
            if let color {
                (color.blended(withFraction: 0.25, of: .black) ?? color).setFill()
                base.fill()
                color.setFill()
                top.fill()
            } else {
                // 枠だけのときはテンプレート画像にして、メニューバーの明暗に合わせる
                NSColor.black.setStroke()
                base.lineWidth = 1.3
                base.stroke()
                top.lineWidth = 1
                top.stroke()
            }
            return true
        }
        image.isTemplate = color == nil
        image.accessibilityDescription = description
        return image
    }
}
