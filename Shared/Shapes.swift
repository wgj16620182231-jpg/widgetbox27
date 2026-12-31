import SwiftUI

struct IconShape: Shape {
    var kind: IconShapeKind

    func path(in rect: CGRect) -> Path {
        switch kind {
        case .none, .rounded:
            return RoundedRectangle(cornerRadius: rect.width * 0.24, style: .continuous).path(in: rect)
        case .squircle:
            return RoundedRectangle(cornerRadius: rect.width * 0.36, style: .continuous).path(in: rect)
        case .circle:
            return Circle().path(in: rect)
        case .heart:
            return heartPath(in: rect)
        case .flower:
            return polarPath(in: rect, lobes: 8, depth: 0.16)
        case .blob:
            return polarPath(in: rect, lobes: 5, depth: 0.13)
        case .clover:
            return cloverPath(in: rect)
        }
    }

    private func heartPath(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width, h = rect.height
        let x = rect.minX, y = rect.minY
        path.move(to: CGPoint(x: x + w * 0.5, y: y + h * 0.96))
        path.addCurve(to: CGPoint(x: x + w * 0.04, y: y + h * 0.42),
                      control1: CGPoint(x: x + w * 0.18, y: y + h * 0.74),
                      control2: CGPoint(x: x + w * 0.02, y: y + h * 0.58))
        path.addCurve(to: CGPoint(x: x + w * 0.5, y: y + h * 0.30),
                      control1: CGPoint(x: x + w * 0.05, y: y + h * 0.14),
                      control2: CGPoint(x: x + w * 0.34, y: y + h * 0.06))
        path.addCurve(to: CGPoint(x: x + w * 0.96, y: y + h * 0.42),
                      control1: CGPoint(x: x + w * 0.66, y: y + h * 0.06),
                      control2: CGPoint(x: x + w * 0.95, y: y + h * 0.14))
        path.addCurve(to: CGPoint(x: x + w * 0.5, y: y + h * 0.96),
                      control1: CGPoint(x: x + w * 0.98, y: y + h * 0.58),
                      control2: CGPoint(x: x + w * 0.82, y: y + h * 0.74))
        path.closeSubpath()
        return path
    }

    /// Scalloped / wavy outline from a polar radius modulation.
    private func polarPath(in rect: CGRect, lobes: Int, depth: CGFloat) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let base = min(rect.width, rect.height) / 2
        let steps = 144
        for step in 0...steps {
            let angle = CGFloat(step) / CGFloat(steps) * 2 * .pi
            let radius = base * (1 - depth + depth * cos(angle * CGFloat(lobes)))
            let point = CGPoint(x: center.x + cos(angle) * radius,
                                y: center.y + sin(angle) * radius)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }

    private func cloverPath(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(rect.width, rect.height) * 0.30
        let offset = min(rect.width, rect.height) * 0.20
        let centers = [
            CGPoint(x: rect.midX - offset, y: rect.midY - offset),
            CGPoint(x: rect.midX + offset, y: rect.midY - offset),
            CGPoint(x: rect.midX - offset, y: rect.midY + offset),
            CGPoint(x: rect.midX + offset, y: rect.midY + offset)
        ]
        for center in centers {
            path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }
        return path
    }
}
