import SwiftUI

/// Reihe herabhängender Eiszapfen (für Temperaturen unter 0 °C)
struct IcicleShape: Shape {
    var seed: Int = 0

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let lengths: [CGFloat] = [0.55, 1.0, 0.7, 0.9, 0.45, 0.8, 0.6, 0.95, 0.5, 0.75, 0.4, 0.85]
        let count = max(6, Int(rect.width / 15))
        let w = rect.width / CGFloat(count)
        for i in 0..<count {
            let x = rect.minX + CGFloat(i) * w
            let len = rect.height * lengths[(i + seed) % lengths.count]
            let inset = w * 0.08
            p.move(to: CGPoint(x: x + inset, y: rect.minY))
            p.addLine(to: CGPoint(x: x + w - inset, y: rect.minY))
            p.addQuadCurve(to: CGPoint(x: x + w * 0.5, y: rect.minY + len),
                           control: CGPoint(x: x + w * 0.72, y: rect.minY + len * 0.45))
            p.addQuadCurve(to: CGPoint(x: x + inset, y: rect.minY),
                           control: CGPoint(x: x + w * 0.28, y: rect.minY + len * 0.45))
            p.closeSubpath()
        }
        return p
    }
}

struct IcicleRow: View {
    var seed: Int = 0

    var body: some View {
        ZStack(alignment: .top) {
            IcicleShape(seed: seed)
                .fill(LinearGradient(colors: [.white.opacity(0.95), .cyan.opacity(0.55), .cyan.opacity(0.15)],
                                     startPoint: .top, endPoint: .bottom))
            IcicleShape(seed: seed)
                .stroke(Color.white.opacity(0.6), lineWidth: 0.6)
            // Schneekante
            Capsule().fill(Color.white.opacity(0.9)).frame(height: 3)
        }
        .shadow(color: .cyan.opacity(0.5), radius: 3)
        .allowsHitTesting(false)
    }
}
