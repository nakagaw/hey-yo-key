// アプリアイコンを作る。使い方は scripts/make-icon.sh
import AppKit

@main
struct MakeIcon {
    @MainActor static func main() throws {
        let images = URL(fileURLWithPath: CommandLine.arguments[1])
        let iconset = URL(fileURLWithPath: CommandLine.arguments[2])
        for pt in [16, 32, 128, 256, 512] {
            try png(pt, images).write(to: iconset.appendingPathComponent("icon_\(pt)x\(pt).png"))
            try png(pt * 2, images).write(to: iconset.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
        }
        try png(256, images).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
    }

    static func png(_ size: Int, _ images: URL) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        IconArt.draw(in: CGRect(x: 0, y: 0, width: size, height: size), imageFolder: images)
        NSGraphicsContext.current = nil
        return rep.representation(using: .png, properties: [:])!
    }
}
