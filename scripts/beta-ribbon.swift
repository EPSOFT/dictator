import AppKit
import CoreText

let root = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? FileManager.default.currentDirectoryPath)
let output = root.appendingPathComponent("App/Teleharness.icon/Assets/BetaRibbon.svg")

let label = "BETA"
let side: CGFloat = 1024
let distance: CGFloat = 0.25 * side
let band: CGFloat = 0.165 * side
let ribbonTop = CGColor(srgbRed: 1.0, green: 0.333, blue: 0.282, alpha: 1)
let ribbonBottom = CGColor(srgbRed: 0.839, green: 0.098, blue: 0.075, alpha: 1)
let ribbonEdge = CGColor(srgbRed: 0.557, green: 0.047, blue: 0.031, alpha: 1)
let tracking: CGFloat = 0.12

func labelFont(size: CGFloat) -> CTFont {
    let base = NSFont.systemFont(ofSize: size, weight: .heavy)
    let rounded = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    return rounded as CTFont
}

func labelLine(fontSize: CGFloat) -> CTLine {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: labelFont(size: fontSize),
        .kern: fontSize * tracking
    ]
    return CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attributes))
}

func lineWidth(fontSize: CGFloat) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(labelLine(fontSize: fontSize), nil, nil, nil)) - fontSize * tracking
}

func labelMetrics() -> (fontSize: CGFloat, width: CGFloat, capHeight: CGFloat) {
    let probe: CGFloat = 100
    let capRatio = CTFontGetCapHeight(labelFont(size: probe)) / probe
    let chord = 2 * (distance - band * 0.25) * 0.78
    let fontSize = min(band * 0.52 / capRatio, chord / lineWidth(fontSize: probe) * probe)
    return (fontSize, lineWidth(fontSize: fontSize), CTFontGetCapHeight(labelFont(size: fontSize)))
}

func number(_ value: CGFloat) -> String {
    String(format: "%.2f", value)
}

func svgPath(_ path: CGPath) -> String {
    var parts: [String] = []
    func point(_ p: CGPoint) -> String { number(p.x) + " " + number(p.y) }
    path.applyWithBlock { element in
        let points = element.pointee.points
        switch element.pointee.type {
        case .moveToPoint: parts.append("M" + point(points[0]))
        case .addLineToPoint: parts.append("L" + point(points[0]))
        case .addQuadCurveToPoint: parts.append("Q" + point(points[0]) + " " + point(points[1]))
        case .addCurveToPoint: parts.append("C" + point(points[0]) + " " + point(points[1]) + " " + point(points[2]))
        case .closeSubpath: parts.append("Z")
        @unknown default: break
        }
    }
    return parts.joined()
}

func labelPath() -> CGPath {
    let metrics = labelMetrics()
    let path = CGMutablePath()
    for run in CTLineGetGlyphRuns(labelLine(fontSize: metrics.fontSize)) as! [CTRun] {
        let count = CTRunGetGlyphCount(run)
        let attributes = CTRunGetAttributes(run) as! [CFString: Any]
        let font = attributes[kCTFontAttributeName] as! CTFont
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
        for index in 0..<count {
            guard let glyph = CTFontCreatePathForGlyph(font, glyphs[index], nil) else { continue }
            let transform = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: positions[index].x - metrics.width / 2, y: -metrics.capHeight / 2)
            path.addPath(glyph, transform: transform)
        }
    }
    return path
}

func hex(_ color: CGColor) -> String {
    let components = color.components!
    return String(format: "#%02X%02X%02X", Int((components[0] * 255).rounded()), Int((components[1] * 255).rounded()), Int((components[2] * 255).rounded()))
}

let center = number(side - distance / sqrt(2)) + " " + number(distance / sqrt(2))
let half = band / 2
let edge = side * 0.004
let length = side * 2
let svg = """
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>
<linearGradient id="band" x1="0" y1="\(number(-half))" x2="0" y2="\(number(half))" gradientUnits="userSpaceOnUse">
<stop offset="0" stop-color="\(hex(ribbonTop))"/>
<stop offset="1" stop-color="\(hex(ribbonBottom))"/>
</linearGradient>
</defs>
<g transform="translate(\(center)) rotate(45)">
<rect x="\(number(-length / 2))" y="\(number(-half))" width="\(number(length))" height="\(number(band))" fill="url(#band)"/>
<rect x="\(number(-length / 2))" y="\(number(-half + edge * 2))" width="\(number(length))" height="\(number(edge))" fill="#FFFFFF" fill-opacity="0.3"/>
<rect x="\(number(-length / 2))" y="\(number(-half))" width="\(number(length))" height="\(number(edge))" fill="\(hex(ribbonEdge))"/>
<rect x="\(number(-length / 2))" y="\(number(half - edge))" width="\(number(length))" height="\(number(edge))" fill="\(hex(ribbonEdge))"/>
<path d="\(svgPath(labelPath()))" fill="#FFFFFF"/>
</g>
</svg>

"""
try svg.write(to: output, atomically: true, encoding: .utf8)
print("wrote \(output.path)")
