// Rebuild both checked-in icons with: swift scripts/make-icon.swift
// The renderer runs only when regenerating artwork, never in the app.

import AppKit
import simd
import SwiftUI
import ImageIO
import UniformTypeIdentifiers

// The glass orb is a sum of rotated Gaussians. Each contributes a smooth
// field of light or shade. The strengths are signed sRGB code values.
// Lengths are in design units, with (0, 0) at the upper left.
let design = 1254.0
typealias Lobe = (x: Double, y: Double, sx: Double, sy: Double, degrees: Double,
                  red: Double, green: Double, blue: Double)
let lights: [Lobe] = [
    // Atmosphere and inner shadow
    (614.76, 609.23, 264.98, 214.05, 87.71, 170.28, 232.81, 328.24),
    (547.33, 665.54, 146.85, 111.35, 76.53, -21.50, -45.75, -90.83),
    (642.19, 560.39, 180.13, 126.35, 74.00, 10.90, -17.32, -52.52),
    (623.74, 1151.57, 213.34, 118.10, 2.79, -9.77, -11.77, -15.03),
    (558.75, 91.43, 221.68, 138.22, -24.72, -10.53, -12.20, -15.86),
    (982.83, 742.27, 106.98, 74.20, -52.05, -6.44, -6.81, -8.28),
    (129.52, 591.72, 257.55, 88.68, -80.70, -2.19, -2.12, -1.40),
    (1064.99, 245.75, 138.53, 77.93, 63.09, 0.53, 0.94, 2.67),
    (299.69, 670.64, 67.45, 26.78, 86.15, -18.22, -15.66, -12.74),
    (1004.85, 966.44, 211.79, 60.96, -50.89, -1.47, -0.96, -0.29),
    (233.44, 1077.90, 122.75, 88.01, 60.14, -0.42, 0.57, 2.00),
    (120.48, 667.65, 121.64, 47.94, -87.20, 1.68, 2.58, 2.78),
    (1234.00, 1234.00, 390.00, 70.44, -86.13, -0.03, -1.00, -0.85),
    (104.07, 20.00, 325.10, 60.84, -41.09, 0.05, -0.81, -1.09),
    (564.38, 1034.01, 55.36, 37.10, -50.33, 1.74, 2.28, 3.52),
    (126.38, 1234.00, 390.00, 138.85, 41.47, 0.39, -0.51, -0.84),
    (446.86, 1027.70, 32.38, 24.65, 42.50, 1.63, 0.86, 2.82),
    // Upper rim and cool shoulder
    (634.59, 315.28, 109.99, 49.16, -1.80, 80.00, 78.60, 72.76),
    (465.76, 374.54, 117.35, 44.97, -35.13, 76.74, 80.33, 62.00),
    (628.93, 344.24, 83.94, 27.71, -5.43, -20.98, -31.09, -33.50),
    (356.32, 419.15, 57.39, 34.62, -62.13, -13.84, -18.07, -9.48),
    (653.90, 402.69, 63.11, 21.87, -17.19, 2.64, -4.96, -13.83),
    (696.88, 275.03, 48.27, 16.35, 18.00, -12.28, -15.25, -10.05),
    (543.84, 279.09, 88.08, 27.80, -20.04, -24.56, -24.15, -9.23),
    (741.78, 372.52, 45.93, 19.00, 29.52, -34.13, -33.13, -24.41),
    (817.35, 362.46, 83.67, 24.07, 47.83, -12.83, -13.57, -5.46),
    (441.76, 402.09, 72.59, 12.52, -44.21, 13.30, 22.83, 2.97),
    (765.68, 202.70, 66.18, 34.99, 9.96, 6.22, 4.84, 5.59),
    (329.65, 373.33, 79.77, 38.23, -15.92, 5.88, 6.12, 3.13),
    (463.80, 345.15, 57.39, 19.45, -24.26, -7.21, -5.39, 7.44),
    (493.58, 420.22, 44.56, 15.86, -35.77, 9.91, 7.28, 12.77),
    (422.00, 395.67, 46.63, 14.04, -48.26, 14.49, 9.61, 7.95),
    (523.73, 200.67, 58.11, 18.40, -16.45, 1.67, 1.23, 2.39),
    // Directional light sweeps around the outside of the glass.
    (769, 391, 86, 43, 41, 59, 58, 52),
    (731, 430, 91, 47, -8, 33, 19, 7),
    (813, 508, 102, 60, 65, 26, 24, 17),
    (847, 677, 112, 55, -77, 28, 24, 22),
    (800, 717, 80, 36, -46, 16, 13, 10),
    (708, 674, 124, 58, -38, 12, 10, 5),
    (827, 471, 59, 20, 50, 23, 14, 7),
    (839, 500, 26, 13, 57, 19, 20, 12),
    (820, 467, 24, 7, 52, 14, 17, 2),
    (798, 474, 49, 23, -16, 32, 22, 12),
    (748, 474, 88, 12, -8, 10, 12, 8),
    (828, 550, 74, 19, -76, 10, 18, 14),
    (734, 564, 121, 40, -37, 12, 4, -1),
    (761, 608, 109, 41, -39, -20, -16, -8),
    (791, 684, 109, 40, -47, -8, -4, 5),
    (671, 416, 80, 23, 26, -10, -10, -6),
    (688, 841, 51, 14, -19, 6, -2, 6),
    (489, 403, 69, 23, -35, -9, 0, 4),
    (697, 604, 97, 48, -39, -16, -11, -6),
    (751, 693, 77, 29, -33, -12, -9, 3),
    (810, 454, 30, 9, 46, 7, 6, -12),
    (839, 518, 18, 10, -70, -1, 6, 4),
    (605, 447, 65, 16, -19, -11, -11, -4),
    (639, 477, 65, 14, -21, -8, 2, 3),
    (584, 734, 85, 25, -2, 11, 8, 2),
    (627, 906, 45, 12, 9, 10, 9, -2),
    // Lower rim and dispersed colour
    (422.23, 760.95, 111.41, 62.97, 57.93, 109.05, 97.69, 85.27),
    (592.27, 916.01, 84.47, 59.73, 5.17, 53.83, 55.62, 60.77),
    (771.87, 858.02, 112.97, 64.13, -35.44, 66.21, 66.11, 72.10),
    (709.27, 806.41, 125.80, 62.39, -32.66, 11.35, -2.51, -22.52),
    (428.29, 738.71, 95.29, 23.03, 62.57, -19.34, -19.83, -20.33),
    (664.05, 900.66, 63.30, 32.62, -2.86, 44.34, 24.08, -2.88),
    (586.56, 765.76, 75.98, 23.67, -0.19, 17.97, 14.38, 10.06),
    (808.73, 826.53, 80.65, 31.88, -49.90, 22.88, 22.81, 18.59),
    (454.07, 818.09, 31.95, 11.17, 30.01, 44.64, 8.38, -3.79),
    (500.65, 910.52, 67.15, 21.68, 37.11, 22.58, 21.81, 15.92),
    (403.94, 747.02, 46.34, 14.18, 53.39, 32.34, 30.78, 0.21),
    (495.21, 756.38, 39.09, 15.12, 30.42, -15.72, -18.87, -15.61),
    (469.42, 724.79, 28.53, 17.17, 16.80, 27.93, 14.83, -5.11),
    (369.56, 774.60, 53.30, 11.56, 59.61, 20.04, 20.50, 13.70),
    (786.74, 828.28, 30.49, 10.13, -37.84, 23.39, 14.82, 0.44),
    (565.37, 843.89, 95.45, 11.85, 20.78, 12.67, 14.05, 10.76),
    (403.65, 757.03, 27.96, 11.95, 45.08, 5.71, -15.76, -13.92),
    (718.97, 756.45, 59.96, 20.63, -37.57, 12.34, 11.19, 7.61),
    (531.98, 863.00, 54.34, 9.45, 24.88, 12.49, 12.23, 6.29),
    (648.66, 906.08, 26.36, 8.81, -14.35, 13.48, 8.27, -3.48),
    (602.84, 943.34, 38.86, 17.03, 16.19, 16.86, 12.25, 7.61),
    (739.55, 827.16, 41.38, 21.52, -16.89, 10.14, -3.02, -0.91),
    (467.23, 908.81, 90.44, 34.74, 34.36, -0.61, 0.69, 9.12),
    (430.63, 804.38, 36.42, 10.90, 19.78, -4.08, 17.52, -1.32),
    (734.55, 959.78, 131.76, 37.49, 16.72, 1.83, 2.12, 1.63),
    (893.02, 767.77, 26.73, 23.77, -69.36, -8.99, -7.93, -5.58),
    (474.74, 712.01, 24.43, 7.40, 22.07, -12.03, 2.85, 3.28),
    (653.12, 883.44, 41.96, 13.09, -27.71, 2.55, 7.01, 3.08),
    // Internal reflections
    (357.00, 552.78, 112.10, 43.84, -79.48, 64.28, 60.04, 65.18),
    (526.60, 665.45, 95.52, 40.78, 3.89, -16.35, -17.18, -14.92),
    (452.53, 489.62, 61.89, 38.56, -36.03, 38.72, 53.52, 36.25),
    (535.24, 503.69, 119.71, 22.82, -32.13, 19.70, 13.30, 4.62),
    (424.36, 554.18, 32.90, 9.78, -46.96, 32.50, 10.48, 4.15),
    (464.88, 557.60, 55.20, 34.12, 78.98, 21.13, 13.88, 6.10),
    (382.54, 518.08, 59.30, 15.14, -70.15, -15.87, -18.28, -18.48),
    (618.64, 593.78, 37.46, 27.19, 14.71, 10.85, 5.39, 2.27),
    (425.80, 517.34, 36.98, 13.35, -40.59, 17.40, 1.20, -1.39),
    (457.57, 527.05, 24.29, 9.26, -32.03, 19.97, 14.09, -4.34),
    (418.29, 691.73, 34.87, 16.51, 52.82, 15.65, 12.63, 9.99),
    (363.21, 512.10, 59.13, 14.26, -66.53, 11.25, 8.28, -1.87),
    (567.29, 536.57, 37.22, 15.58, -26.28, -5.35, -3.93, -3.90),
    (364.14, 659.44, 26.15, 5.66, 79.43, 10.79, 7.34, 2.06),
    (606.07, 485.72, 77.56, 10.88, -27.82, -2.91, 3.73, -0.17),
]

// Each filament follows a cubic Bézier with a different spread at each end.
typealias Filament = (x0: Double, y0: Double, x1: Double, y1: Double,
                      x2: Double, y2: Double, x3: Double, y3: Double,
                      startWidth: Double, endWidth: Double,
                      red: Double, green: Double, blue: Double)
let filaments: [Filament] = [
    // Glancing highlights on the uninterrupted rim.
    (530,322, 677,255, 815,375, 860,495, 5,2.1, 9,7,5),
    (568,320, 685,265, 835,391, 858,509, 14,4, 10,9,6),
    (365,593, 450,499, 485,491, 556,485, 2,9, 8,7,3),
    // Reflected arcs brush the surface at different angles.
    (590,369, 688,346, 786,399, 844,492, 11,2.2, 18,15,9),
    (676,374, 758,388, 808,429, 855,519, 4,1.5, 12,8,4),
    (456,546, 594,481, 751,370, 858,512, 10,1.8, 18,17,10),
    (575,484, 674,429, 782,395, 857,518, 2.1,1.4, 12,11,7),
    (652,557, 731,487, 811,461, 852,508, 17,1.5, 16,12,6),
    (722,506, 766,477, 813,468, 851,500, 3,1.2, 9,7,7),
    (515,749, 675,770, 831,654, 846,494, 18,2, 12,9,5),
    (666,717, 791,655, 842,557, 845,486, 10,2, 10,13,9),
    (582,845, 726,863, 872,741, 881,626, 16,4, 11,11,5),
    // Light curves back on itself in the bottom of the glass.
    (340,590, 354,774, 519,888, 715,902, 6,3, 12,10,5),
    (413,775, 482,846, 608,896, 703,899, 2.4,1.9, 17,13,6),
    (388,743, 474,839, 598,898, 724,901, 12,9, 14,13,8),
    (410,704, 473,814, 578,874, 659,890, 8,4, 12,10,5),
    (341,615, 353,698, 382,726, 424,781, 2.4,4, 10,9,6),
    (357,637, 369,722, 418,788, 492,831, 8,2, -8,-5,1),
    (401,597, 392,700, 494,754, 588,771, 6,12, 10,10,5)
]

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

// Accumulate all lobes in floating point before clipping the final exposure.
struct Field {
    let size: Int
    let scale: Double
    private var pixels: [SIMD3<Float>]

    init(size: Int) {
        self.size = size
        self.scale = Double(size) / design
        pixels = .init(repeating: .zero, count: size * size)
    }

    // Project a rotated Gaussian onto each scanline. A unit pixel has
    // variance 1/12, so broaden very thin highlights and conserve energy.
    private mutating func add(_ l: Lobe) {
        // Fit the light sources and their rotated footprints to a round envelope.
        let width = 1.12, heightFactor = 0.95
        let x = (627 + (l.x - 614) * width) * scale - 0.5
        let y = (627 + (l.y - 619) * heightFactor) * scale - 0.5
        let sx = l.sx * scale, sy = l.sy * scale
        let theta = l.degrees * .pi / 180
        let c = cos(theta), s = sin(theta)
        let vx = sx * sx + 1.0 / 12, vy = sy * sy + 1.0 / 12
        let variance = (vx * s * s + vy * c * c) * heightFactor * heightFactor
        let det = vx * vy * pow(width * heightFactor, 2)
        let slope = (vx - vy) * s * c * width * heightFactor / variance
        let energy = sx * sy / sqrt(vx * vy)
        let exponent = -0.5 * variance / det
        let radius = 4.6 * sqrt(det / variance)
        let height = 4.6 * sqrt(variance)
        let color = SIMD3<Float>(Float(l.red), Float(l.green), Float(l.blue))
        let top = max(0, Int(ceil(y - height)))
        let bottom = min(size, Int(ceil(y + height)))
        guard top < bottom else { return }
        for j in top..<bottom {
            let dy = Double(j) - y
            let mid = x + slope * dy
            let strength = energy * exp(-0.5 * dy * dy / variance)
            let start = max(0, Int(ceil(mid - radius)))
            let end = min(size, Int(ceil(mid + radius)))
            guard start < end else { continue }
            for i in start..<end {
                let dx = Double(i) - mid
                pixels[j * size + i] += color * Float(strength * exp(exponent * dx * dx))
            }
        }
    }

    // Integrate along the curve by arc length. The derivative compensates
    // for unequal spacing of samples at bends. Fade out both ends.
    private mutating func trace(_ f: Filament) {
        let a = SIMD2(f.x0, f.y0), b = SIMD2(f.x1, f.y1)
        let c = SIMD2(f.x2, f.y2), d = SIMD2(f.x3, f.y3)
        let length = simd_length(b - a) + simd_length(c - b) + simd_length(d - c)
        let spacing = hypot(min(f.startWidth, f.endWidth), 0.26 / scale)
        let steps = max(1, Int(ceil(length / spacing)))
        for i in 0..<steps {
            let t = (Double(i) + 0.5) / Double(steps), u = 1 - t
            let p = a * (u*u*u) + b * (3*u*u*t) + c * (3*u*t*t) + d * (t*t*t)
            let tangent = (b-a) * (u*u) + (c-b) * (2*u*t) + (d-c) * (t*t)
            let speed = 3 * simd_length(tangent)
            let w = f.startWidth * u + f.endWidth * t
            let envelope = pow(4*u*t, 0.65)
            let gain = envelope * speed / (Double(steps) * w * sqrt(2 * .pi))
            add((p.x, p.y, w, w, 0, f.red * gain, f.green * gain, f.blue * gain))
        }
    }

    // The primary contour is a circle. Vary only the intensity and focus
    // along its circumference. A dark band outside the rim separates it
    // from the surrounding halo without a hard outline.
    private func shade(_ p: SIMD3<Float>, x: Double, y: Double) -> SIMD3<Float> {
        func bell(_ z: Double) -> Double { exp(-0.5 * z * z) }
        func smooth(_ z: Double) -> Double {
            let t = min(1, max(0, z))
            return t * t * (3 - 2 * t)
        }
        let r = hypot(x, y)
        let d = r - 300
        let a = atan2(y, x)
        var light = SIMD3<Double>(p)
        // Cool transmitted light behind the bright outer rim.
        let w = bell((a + 0.055) / 0.405) * bell((r - 282) / 150) * smooth((r - 40) / 155)
        let core = 0.065 * bell(d / 12) + 0.245 * bell(d / 37)
                 + 0.34 * bell(d / 75) + 0.15 * bell(d / 117)
        let inner = 1 / (1 + exp((r - 254) / 19))
        let glass = SIMD3(0.91, 0.97, 1.15) * core + SIMD3(0.36, 0.42, 0.64) * inner
        light += (SIMD3(243.0, 243.0, 240.0) - light) * glass * w

        let left = 0.5 + 0.5 * cos(a + 2.56)
        let sheen = 0.53 + 0.47 * cos(3 * a + 0.5)
        let edge = (6 + 12 * sheen) * bell(d / (2.5 + 4 * left))
        let soft = (6 + 9 * left) * bell(d / 19) - 9 * bell((d - 49) / 36)
        let ring = (1 - 0.45 * bell((a - 0.21) / 0.38)) * (edge + soft)
        return SIMD3<Float>(light + SIMD3(1.0, 0.96, 0.56) * ring)
    }

    mutating func render() -> CGImage {
        for light in lights { add(light) }
        for filament in filaments { trace(filament) }
        // A fixed dither keeps the night sky smooth and the output repeatable.
        var seed: UInt32 = 417
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for (i, source) in pixels.enumerated() {
            let x = (Double(i % size) + 0.5) / scale - 627
            let y = (Double(i / size) + 0.5) / scale - 627
            let p = shade(source, x: x, y: y)
            seed = 1664525 &* seed &+ 1013904223
            let grain = (Double(seed) / 4294967296 - 0.5) * 1.5
            func sample(_ channel: Float, _ floor: Double) -> UInt8 {
                UInt8(clamping: Int((floor + Double(channel) + grain).rounded()))
            }
            bytes[4*i] = sample(p.x, 7.5)
            bytes[4*i+1] = sample(p.y, 9)
            bytes[4*i+2] = sample(p.z, 22)
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: size * 4, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}

// Match the project's existing 824 / 1024 macOS icon grid. Render the field
// afresh at each scale so small highlights survive in the Dock.
func icon(size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                         bytesPerRow: 0, space: sRGB,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let ratio = Double(size) / 1024
    ctx.scaleBy(x: ratio, y: ratio)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let outline = RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: body).cgPath
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * ratio), blur: 28 * ratio,
                  color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(outline)
    ctx.setFillColor(CGColor(gray: 0.04, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(outline)
    ctx.clip()
    ctx.interpolationQuality = .high
    var image = Field(size: max(128, Int(ceil(body.width * ratio))))
    ctx.draw(image.render(), in: body)
    ctx.restoreGState()
    ctx.addPath(outline)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.14))
    ctx.setLineWidth(3)
    ctx.strokePath()
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) throws {
    guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dst, image, nil)
    guard CGImageDestinationFinalize(dst) else { throw CocoaError(.fileWriteUnknown) }
}

func exportIcons() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let iconset = scratch.appendingPathComponent("AppIcon.iconset")
    try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: scratch) }

    for points in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let suffix = scale == 2 ? "@2x" : ""
            let file = "icon_\(points)x\(points)\(suffix).png"
            try write(icon(size: points * scale), to: iconset.appendingPathComponent(file))
        }
    }

    let icns = scratch.appendingPathComponent("AppIcon.icns")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }

    let preview = iconset.appendingPathComponent("icon_128x128@2x.png")
    try Data(contentsOf: icns).write(to: root.appendingPathComponent("Resources/AppIcon.icns"), options: .atomic)
    try Data(contentsOf: preview).write(to: root.appendingPathComponent("docs/icon.png"), options: .atomic)
    print("Wrote Resources/AppIcon.icns and docs/icon.png")
}

do {
    try exportIcons()
} catch {
    FileHandle.standardError.write(Data("Could not render the Lid Bloom icon. \(error)\n".utf8))
    exit(1)
}
