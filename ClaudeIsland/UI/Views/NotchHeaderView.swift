//
//  NotchHeaderView.swift
//  VibeNotchMulti
//
//  Star-Sea Cat mascot emblem & paw accent icons matching AGY "Gemini 猫娘 · 星海"
//

import SwiftUI

/// Adorable heterochromia Star-Cat emblem (lavender ears + pink inner ears + star-gold & rose-pink eyes + star hairpin)
struct StarCatIcon: View {
    let size: CGFloat
    var animateLegs: Bool = false

    init(size: CGFloat = 16, animateLegs: Bool = false) {
        self.size = size
        self.animateLegs = animateLegs
    }

    var body: some View {
        Canvas { context, canvasSize in
            let s = min(canvasSize.width, canvasSize.height)
            let cx = canvasSize.width * 0.5
            let headCy = s * 0.58
            let rx = s * 0.42
            let ry = s * 0.34

            // Left outer ear
            let leftEar = Path { p in
                p.move(to: CGPoint(x: cx - rx * 0.86, y: headCy - ry * 0.18))
                p.addQuadCurve(
                    to: CGPoint(x: cx - rx * 0.74, y: headCy - ry * 1.42),
                    control: CGPoint(x: cx - rx * 0.98, y: headCy - ry * 0.92)
                )
                p.addQuadCurve(
                    to: CGPoint(x: cx - rx * 0.14, y: headCy - ry * 0.86),
                    control: CGPoint(x: cx - rx * 0.34, y: headCy - ry * 1.24)
                )
                p.closeSubpath()
            }

            // Right outer ear
            let rightEar = Path { p in
                p.move(to: CGPoint(x: cx + rx * 0.86, y: headCy - ry * 0.18))
                p.addQuadCurve(
                    to: CGPoint(x: cx + rx * 0.74, y: headCy - ry * 1.42),
                    control: CGPoint(x: cx + rx * 0.98, y: headCy - ry * 0.92)
                )
                p.addQuadCurve(
                    to: CGPoint(x: cx + rx * 0.14, y: headCy - ry * 0.86),
                    control: CGPoint(x: cx + rx * 0.34, y: headCy - ry * 1.24)
                )
                p.closeSubpath()
            }

            let headOval = Path(ellipseIn: CGRect(x: cx - rx, y: headCy - ry, width: rx * 2, height: ry * 2))

            let lavender = TerminalColors.catLavender
            context.fill(leftEar, with: .color(lavender))
            context.fill(rightEar, with: .color(lavender))
            context.fill(headOval, with: .color(lavender))

            // Pink inner ears
            let leftInner = Path { p in
                p.move(to: CGPoint(x: cx - rx * 0.72, y: headCy - ry * 0.42))
                p.addLine(to: CGPoint(x: cx - rx * 0.66, y: headCy - ry * 1.12))
                p.addLine(to: CGPoint(x: cx - rx * 0.30, y: headCy - ry * 0.78))
                p.closeSubpath()
            }
            let rightInner = Path { p in
                p.move(to: CGPoint(x: cx + rx * 0.72, y: headCy - ry * 0.42))
                p.addLine(to: CGPoint(x: cx + rx * 0.66, y: headCy - ry * 1.12))
                p.addLine(to: CGPoint(x: cx + rx * 0.30, y: headCy - ry * 0.78))
                p.closeSubpath()
            }
            context.fill(leftInner, with: .color(TerminalColors.catPink.opacity(0.95)))
            context.fill(rightInner, with: .color(TerminalColors.catPink.opacity(0.95)))

            // Deep midnight velvety inner face
            let faceRx = rx * 0.84
            let faceRy = ry * 0.82
            let faceOval = Path(ellipseIn: CGRect(x: cx - faceRx, y: headCy - faceRy + s * 0.02, width: faceRx * 2, height: faceRy * 2))
            context.fill(faceOval, with: .color(Color(red: 0.085, green: 0.095, blue: 0.195)))

            // Heterochromia eyes: Left = Star-Gold (#FFD666), Right = Sakura-Pink (#FF9EC7)
            let eyeY = headCy + ry * 0.04
            let eyeOffset = rx * 0.36
            let eyeR = max(1.3, s * 0.105)
            let leftEye = Path(ellipseIn: CGRect(x: cx - eyeOffset - eyeR, y: eyeY - eyeR, width: eyeR * 2, height: eyeR * 2))
            let rightEye = Path(ellipseIn: CGRect(x: cx + eyeOffset - eyeR, y: eyeY - eyeR, width: eyeR * 2, height: eyeR * 2))
            context.fill(leftEye, with: .color(TerminalColors.amber))
            context.fill(rightEye, with: .color(TerminalColors.catPink))

            // Tiny white eye sparkle
            let hiR = max(0.55, eyeR * 0.36)
            context.fill(
                Path(ellipseIn: CGRect(x: cx - eyeOffset - eyeR * 0.4, y: eyeY - eyeR * 0.55, width: hiR * 2, height: hiR * 2)),
                with: .color(.white.opacity(0.95))
            )
            context.fill(
                Path(ellipseIn: CGRect(x: cx + eyeOffset - eyeR * 0.4, y: eyeY - eyeR * 0.55, width: hiR * 2, height: hiR * 2)),
                with: .color(.white.opacity(0.95))
            )

            // Cute little "w" mouth (visible at >= 13pt)
            if s >= 13 {
                let my = eyeY + eyeR * 1.15
                let mw = s * 0.09
                let mouth = Path { p in
                    p.move(to: CGPoint(x: cx - mw, y: my))
                    p.addQuadCurve(to: CGPoint(x: cx, y: my), control: CGPoint(x: cx - mw * 0.5, y: my + s * 0.065))
                    p.addQuadCurve(to: CGPoint(x: cx + mw, y: my), control: CGPoint(x: cx + mw * 0.5, y: my + s * 0.065))
                }
                context.stroke(
                    mouth,
                    with: .color(.white.opacity(0.88)),
                    style: StrokeStyle(lineWidth: max(0.9, s * 0.045), lineCap: .round, lineJoin: .round)
                )
            }

            // Tiny 4-point star hairpin on right ear
            let px = cx + rx * 0.62
            let py = headCy - ry * 0.92
            let pr = max(1.4, s * 0.13)
            let star = Path { p in
                p.move(to: CGPoint(x: px, y: py - pr))
                p.addQuadCurve(to: CGPoint(x: px + pr, y: py), control: CGPoint(x: px + pr * 0.24, y: py - pr * 0.24))
                p.addQuadCurve(to: CGPoint(x: px, y: py + pr), control: CGPoint(x: px + pr * 0.24, y: py + pr * 0.24))
                p.addQuadCurve(to: CGPoint(x: px - pr, y: py), control: CGPoint(x: px - pr * 0.24, y: py + pr * 0.24))
                p.addQuadCurve(to: CGPoint(x: px, y: py - pr), control: CGPoint(x: px - pr * 0.24, y: py - pr * 0.24))
                p.closeSubpath()
            }
            context.fill(star, with: .color(Color(red: 1.0, green: 0.93, blue: 0.65)))
        }
        .frame(width: size * 1.12, height: size)
    }
}

typealias ClaudeCrabIcon = StarCatIcon
