import SwiftUI

/// Brand palette shared by the icon, banner and screenshot frames.
enum Brand {
    static let navyDeep = Color(red: 0.035, green: 0.075, blue: 0.16)
    static let navy = Color(red: 0.07, green: 0.16, blue: 0.30)
    static let teal = Color(red: 0.08, green: 0.36, blue: 0.47)
    static let brassLight = Color(red: 1.0, green: 0.86, blue: 0.55)
    static let brass = Color(red: 0.91, green: 0.67, blue: 0.29)
    static let brassDark = Color(red: 0.62, green: 0.40, blue: 0.13)
    static let amber = Color(red: 1.0, green: 0.62, blue: 0.10)
}

/// A ship's wheel: rim, eight spokes that run through the rim into turned handles, and a hub.
/// Drawn in a unit square so it scales to any size.
struct ShipsWheel: View {
    var rim: Color = Brand.brass
    var highlight: Color = Brand.brassLight
    var shade: Color = Brand.brassDark

    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let metal = Gradient(colors: [highlight, rim, shade])
            let shading = GraphicsContext.Shading.linearGradient(
                metal, startPoint: CGPoint(x: c.x - s * 0.35, y: c.y - s * 0.45), endPoint: CGPoint(x: c.x + s * 0.35, y: c.y + s * 0.45))

            // Spokes + handles.
            for index in 0..<8 {
                let angle = Double(index) * .pi / 4 + .pi / 8
                var spoke = context
                spoke.translateBy(x: c.x, y: c.y)
                spoke.rotate(by: .radians(angle))
                let width = s * 0.05
                spoke.fill(Path(roundedRect: CGRect(x: s * 0.06, y: -width / 2, width: s * 0.30, height: width), cornerRadius: width / 2),
                           with: shading)
                // Turned handle: neck, bulb, cap.
                spoke.fill(Path(roundedRect: CGRect(x: s * 0.33, y: -s * 0.032, width: s * 0.08, height: s * 0.064), cornerRadius: s * 0.03),
                           with: shading)
                spoke.fill(Path(ellipseIn: CGRect(x: s * 0.385, y: -s * 0.045, width: s * 0.09, height: s * 0.09)), with: shading)
            }

            // Rim (stroked ring with a darker inner edge for depth).
            let rimRadius = s * 0.285
            let ring = Path(ellipseIn: CGRect(x: c.x - rimRadius, y: c.y - rimRadius, width: rimRadius * 2, height: rimRadius * 2))
            context.stroke(ring, with: shading, lineWidth: s * 0.075)
            let inner = rimRadius - s * 0.0375
            context.stroke(Path(ellipseIn: CGRect(x: c.x - inner, y: c.y - inner, width: inner * 2, height: inner * 2)),
                           with: .color(shade.opacity(0.55)), lineWidth: s * 0.008)
            let outer = rimRadius + s * 0.0375
            context.stroke(Path(ellipseIn: CGRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2)),
                           with: .color(highlight.opacity(0.6)), lineWidth: s * 0.006)

            // Hub.
            let hub = s * 0.105
            context.fill(Path(ellipseIn: CGRect(x: c.x - hub, y: c.y - hub, width: hub * 2, height: hub * 2)), with: shading)
            let cap = s * 0.05
            context.fill(Path(ellipseIn: CGRect(x: c.x - cap, y: c.y - cap, width: cap * 2, height: cap * 2)),
                         with: .linearGradient(Gradient(colors: [shade, rim]), startPoint: CGPoint(x: c.x, y: c.y - cap),
                                               endPoint: CGPoint(x: c.x, y: c.y + cap)))
            let pin = s * 0.018
            context.fill(Path(ellipseIn: CGRect(x: c.x - pin, y: c.y - pin, width: pin * 2, height: pin * 2)),
                         with: .color(highlight))
        }
    }
}

/// macOS app icon: deep-sea squircle, a soft horizon of waves, and the brass wheel.
/// Follows Apple's grid: an 824-pt body centred on a 1024-pt canvas.
struct AppIconArt: View {
    var size: CGFloat = 1024

    var body: some View {
        let body = size * 824 / 1024
        ZStack {
            RoundedRectangle(cornerRadius: body * 0.2237, style: .continuous)
                .fill(LinearGradient(colors: [Brand.teal, Brand.navy, Brand.navyDeep], startPoint: .top, endPoint: .bottom))
                .overlay(
                    RadialGradient(colors: [Color.white.opacity(0.22), .clear], center: UnitPoint(x: 0.5, y: 0.18),
                                   startRadius: 0, endRadius: body * 0.6)
                )
                .overlay(waves(width: body).clipShape(RoundedRectangle(cornerRadius: body * 0.2237, style: .continuous)))
                .overlay(
                    RoundedRectangle(cornerRadius: body * 0.2237, style: .continuous)
                        .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0.04)],
                                                     startPoint: .top, endPoint: .bottom), lineWidth: body * 0.006)
                )
                .frame(width: body, height: body)
                .shadow(color: .black.opacity(0.35), radius: size * 0.02, y: size * 0.012)

            ShipsWheel()
                .frame(width: body * 0.9, height: body * 0.9)
                .shadow(color: .black.opacity(0.45), radius: body * 0.025, y: body * 0.018)
        }
        .frame(width: size, height: size)
    }

    private func waves(width: CGFloat) -> some View {
        Canvas { context, size in
            for (index, opacity) in [0.10, 0.07, 0.05].enumerated() {
                var path = Path()
                let baseline = size.height * (0.80 + Double(index) * 0.065)
                path.move(to: CGPoint(x: 0, y: baseline))
                let steps = 48
                for step in 0...steps {
                    let x = size.width * Double(step) / Double(steps)
                    let y = baseline + sin(Double(step) / Double(steps) * .pi * 4 + Double(index)) * size.height * 0.012
                    path.addLine(to: CGPoint(x: x, y: y))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.addLine(to: CGPoint(x: 0, y: size.height))
                path.closeSubpath()
                context.fill(path, with: .color(Color.white.opacity(opacity)))
            }
        }
        .frame(width: width, height: width)
    }
}

/// 1280×640 GitHub banner / social preview: icon, wordmark, tagline, feature chips, and a real popover render.
struct BannerArt: View {
    let popover: NSImage
    let floatingCard: NSImage?

    var body: some View {
        ZStack(alignment: .leading) {
            LinearGradient(colors: [Brand.navyDeep, Brand.navy, Brand.teal.opacity(0.9)], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Brand.brass.opacity(0.18), .clear], center: UnitPoint(x: 0.18, y: 0.3), startRadius: 0, endRadius: 520)
            ShipsWheel(rim: .white.opacity(0.05), highlight: .white.opacity(0.06), shade: .white.opacity(0.03))
                .frame(width: 900, height: 900)
                .offset(x: -330, y: 180)

            HStack(alignment: .center, spacing: 0) {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 18) {
                        AppIconArt(size: 116)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Helmtray")
                                .font(.system(size: 64, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text("for macOS")
                                .font(.system(size: 18, weight: .medium, design: .rounded))
                                .foregroundStyle(Brand.brassLight.opacity(0.9))
                        }
                    }
                    Text("Steer your AI agents and local dev\nstack from the menu bar.")
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineSpacing(4)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            chip("Agent approvals", "checkmark.shield.fill")
                            chip("Risk classifier", "exclamationmark.octagon.fill")
                        }
                        HStack(spacing: 10) {
                            chip("Dev servers", "server.rack")
                            chip("MCP token budget", "cpu")
                            chip("Worktrees", "arrow.triangle.branch")
                        }
                    }
                    Text("Native Swift · zero dependencies · 127.0.0.1 only")
                        .font(.system(size: 15, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.leading, 64)
                Spacer(minLength: 0)
                ZStack(alignment: .topTrailing) {
                    Image(nsImage: popover)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 560)
                        .shadow(color: .black.opacity(0.55), radius: 30, y: 16)
                }
                .padding(.trailing, 56)
                .offset(y: 36)
            }
        }
        .frame(width: 1280, height: 640)
        .clipped()
    }

    private func chip(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.10), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16)))
    }
}

/// Frames a raw screenshot on a soft brand gradient for the README.
struct ShowcaseFrame: View {
    let image: NSImage
    var padding: CGFloat = 36

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: image.size.width, height: image.size.height)
            .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
            .padding(padding)
            .background(LinearGradient(colors: [Brand.navy, Brand.teal.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}
