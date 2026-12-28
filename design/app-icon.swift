// Renders the Laylay app icon: 1024×1024, sRGB, no alpha channel, square.
// A curled sleeping cat in the app's lavender on the app's near-black violet ground.

import CoreGraphics
import Foundation
import ImageIO

let size = 1024
let out = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "icon.png"

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

guard let ctx = CGContext(
    data: nil,
    width: size, height: size,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: srgb,
    // No alpha channel at all — Apple rejects icons with one.
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else { fatalError("no context") }

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(
        colorSpace: srgb,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255,
            CGFloat((hex >> 8) & 0xFF) / 255,
            CGFloat(hex & 0xFF) / 255,
            1,
        ]
    )!
}

let ground = rgb(0x0A0810)
let groundLift = rgb(0x1D1630)
let cat = rgb(0xC6B8F7)

// MARK: - Ground

ctx.setFillColor(ground)
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

// A soft lift behind the cat so the icon has depth at 40px rather than reading flat.
if let gradient = CGGradient(
    colorsSpace: srgb,
    colors: [groundLift, ground] as CFArray,
    locations: [0, 1]
) {
    ctx.drawRadialGradient(
        gradient,
        startCenter: CGPoint(x: 512, y: 512), startRadius: 0,
        endCenter: CGPoint(x: 512, y: 512), endRadius: 640,
        options: []
    )
}

// MARK: - Cat

let centre = CGPoint(x: 530, y: 528)
let curlRadius: CGFloat = 205

/// The curl runs from the shoulders (thick) round to the tail tip (thin).
///
/// It starts 18° *behind* the head so its flat cut end is buried inside the head
/// circle — starting them at the same angle left a small spur poking out of the cat's
/// chest.
let headAngleDegrees: CGFloat = 170
let startAngle: CGFloat = (headAngleDegrees + 18) * .pi / 180
let sweep: CGFloat = 267 * .pi / 180

func widthAt(_ t: CGFloat) -> CGFloat {
    // Eases rather than tapering linearly: a straight taper reads as a wedge, this
    // reads as a body narrowing into a tail.
    // Narrow enough that both corners of the ribbon's cut end fall *inside* the head
    // circle and are swallowed by it. Widening the shoulder to blend the two shapes was
    // tried and did the opposite: it pushed the corner back out and made a spur.
    let eased = pow(t, 1.35)
    return 182 - eased * 148
}

func pointAt(_ t: CGFloat, offset: CGFloat) -> CGPoint {
    let angle = startAngle + sweep * t
    let radius = curlRadius + offset
    return CGPoint(
        x: centre.x + cos(angle) * radius,
        y: centre.y + sin(angle) * radius
    )
}

let steps = 240
let body = CGMutablePath()

// Outer edge forward…
for step in 0 ... steps {
    let t = CGFloat(step) / CGFloat(steps)
    let point = pointAt(t, offset: widthAt(t) / 2)
    if step == 0 { body.move(to: point) } else { body.addLine(to: point) }
}
// …then the inner edge back, closing into one tapering ribbon.
for step in stride(from: steps, through: 0, by: -1) {
    let t = CGFloat(step) / CGFloat(steps)
    body.addLine(to: pointAt(t, offset: -widthAt(t) / 2))
}
body.closeSubpath()

ctx.setFillColor(cat)
ctx.addPath(body)
ctx.fillPath()

// Rounded tail tip, so the ribbon doesn't end in a flat cut.
let tailTip = pointAt(1, offset: 0)
ctx.fillEllipse(in: CGRect(
    x: tailTip.x - widthAt(1) / 2, y: tailTip.y - widthAt(1) / 2,
    width: widthAt(1), height: widthAt(1)
))

// MARK: - Head

let headAngle = headAngleDegrees * .pi / 180
let head = CGPoint(
    x: centre.x + cos(headAngle) * curlRadius,
    y: centre.y + sin(headAngle) * curlRadius
)
let headRadius: CGFloat = 133

ctx.fillEllipse(in: CGRect(
    x: head.x - headRadius, y: head.y - headRadius,
    width: headRadius * 2, height: headRadius * 2
))

// MARK: - Ears

/// Bases sunk *inside* the head so the triangle emerges from the dome rather than
/// perching on it — sitting them on the circumference is what produced a notched
/// crown in the first render.
func ear(baseFrom: CGFloat, baseTo: CGFloat, tip: CGFloat, reach: CGFloat) {
    func onHead(_ degrees: CGFloat, _ scale: CGFloat) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(
            x: head.x + cos(radians) * headRadius * scale,
            y: head.y + sin(radians) * headRadius * scale
        )
    }
    let path = CGMutablePath()
    path.move(to: onHead(baseFrom, 0.86))
    path.addLine(to: onHead(tip, reach))
    path.addLine(to: onHead(baseTo, 0.86))
    path.closeSubpath()
    ctx.addPath(path)
    ctx.fillPath()
}

// A clear valley between them — two ears, not a scallop.
ear(baseFrom: 143, baseTo: 107, tip: 126, reach: 1.60)
ear(baseFrom: 74, baseTo: 38, tip: 57, reach: 1.60)

// MARK: - Closed eye

// One curve, ground-coloured, cut into the head. It is what makes the cat asleep
// rather than merely curled — and it is the first thing to soften at 40px, which is
// fine: the silhouette carries it from there.
ctx.setStrokeColor(ground)
ctx.setLineWidth(17)
ctx.setLineCap(.round)
let eye = CGMutablePath()
eye.addArc(
    center: CGPoint(x: head.x - 4, y: head.y + 22),
    radius: 46,
    startAngle: 205 * .pi / 180,
    endAngle: 335 * .pi / 180,
    clockwise: false
)
ctx.addPath(eye)
ctx.strokePath()

// MARK: - Write

guard let image = ctx.makeImage() else { fatalError("no image") }
let url = URL(fileURLWithPath: out) as CFURL
guard let destination = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)
else { fatalError("no destination") }
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("write failed") }
print("wrote \(out)")
