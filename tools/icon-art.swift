import AppKit

/// アプリアイコンの絵。アイコン全体を1つのキーキャップに見立てる。1024 x 1024 の座標で描く
enum IconArt {
    static func draw(in rect: CGRect, imageFolder: URL) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / 1024, y: rect.height / 1024)
        ctx.interpolationQuality = .high

        let color = Palette.here
        func shade(_ f: CGFloat, _ c: NSColor) -> NSColor { color.blended(withFraction: f, of: c) ?? color }

        // 側面
        let side = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
        NSGradient(starting: shade(0.14, .black), ending: shade(0.34, .black))?.draw(in: side, angle: -90)

        // 指を置く上面。手前の側面が見えるように、少し上に寄せる
        let top = NSRect(x: 172, y: 226, width: 680, height: 650)
        let face = NSBezierPath(roundedRect: top, xRadius: 136, yRadius: 136)
        NSGradient(starting: shade(0.28, .white), ending: color)?.draw(in: face, angle: -90)

        // YOSHIO。足元は上面の縁で切る。右上の「Hey Yo!」は小さいと読めないので、人だけ切り抜く
        guard let image = NSImage(contentsOf: imageFolder.appendingPathComponent("29.png")) else { return }
        face.addClip()
        let crop = CGRect(x: 14, y: 8, width: 202, height: 292) // 元絵 (左上原点) での範囲
        let h: CGFloat = 610
        let k = h / crop.height
        let target = NSRect(x: 512 - crop.width * k / 2, y: top.minY - 12, width: crop.width * k, height: h)
        let body = NSBezierPath(rect: NSRect(x: target.minX, y: target.minY, width: 180 * k, height: h))
        body.append(NSBezierPath(rect: NSRect(x: target.minX, y: target.minY, width: target.width, height: 196 * k)))
        body.addClip()
        image.draw(in: target, from: NSRect(x: crop.minX, y: image.size.height - crop.maxY, width: crop.width, height: crop.height),
                   operation: .sourceOver, fraction: 1)
    }
}
