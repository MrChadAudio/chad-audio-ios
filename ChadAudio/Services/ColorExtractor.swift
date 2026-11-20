import UIKit
import CoreImage

// Accent colour from the current cover (desktop: main-process color() + vivid() in util.ts).

enum ColorExtractor {
    private static let ctx = CIContext(options: [.workingColorSpace: NSNull()])
    private static var cache: [String: [Double]] = [:]

    static func accent(for id: String) async -> [Double]? {
        if let c = cache[id] { return c }
        guard let url = coverURL(id),
              let r = try? await URLSession.shared.data(from: url),
              let img = UIImage(data: r.0) else { return nil }
        guard let rgb = average(img) else { return nil }
        let v = vivid(rgb)
        cache[id] = v
        return v
    }

    static func image(for id: String) async -> UIImage? {
        guard let url = coverURL(id, big: true),
              let r = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: r.0)
    }

    private static func average(_ img: UIImage) -> [Double]? {
        guard let ci = CIImage(image: img) else { return nil }
        let f = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: ci, kCIInputExtentKey: CIVector(cgRect: ci.extent)])
        guard let out = f?.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return [Double(px[0]), Double(px[1]), Double(px[2])]
    }

    /** vivid accent from a sampled cover colour – port of vivid() */
    static func vivid(_ c: [Double]) -> [Double] {
        let r = c[0] / 255, g = c[1] / 255, b = c[2] / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        let l0 = (mx + mn) / 2
        let d = mx - mn
        let s0 = d == 0 ? 0 : d / (1 - abs(2 * l0 - 1))
        var h = 0.0
        if d != 0 {
            if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == g { h = (b - r) / d + 2 }
            else { h = (r - g) / d + 4 }
            h *= 60
            if h < 0 { h += 360 }
        }
        if s0 < 0.12 { return [138, 154, 255] } // grey covers → signature periwinkle
        let s = max(0.62, min(0.9, s0 * 1.3))
        let l = 0.66
        let cc = (1 - abs(2 * l - 1)) * s
        let x = cc * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - cc / 2
        let rgb: [Double]
        switch h {
        case ..<60: rgb = [cc, x, 0]
        case ..<120: rgb = [x, cc, 0]
        case ..<180: rgb = [0, cc, x]
        case ..<240: rgb = [0, x, cc]
        case ..<300: rgb = [x, 0, cc]
        default: rgb = [cc, 0, x]
        }
        return rgb.map { (($0 + m) * 255).rounded() }
    }
}
