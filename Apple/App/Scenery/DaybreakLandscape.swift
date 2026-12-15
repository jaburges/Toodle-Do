import SwiftUI

struct DaybreakLandscape: View {
    /// Use this solid ink over the open sky in the leading half of the header.
    static let foreground = Color(rgb: 0x143733)

    @Environment(\.scenePhase) private var scenePhase
    private let weather = DaybreakWeather.shared

    var body: some View {
        TimelineView(.everyMinute) { time in
            let period = DaybreakPeriod(date: time.date)
            // The latest response may be newer than this minute's scheduled tick.
            let condition = weather.reading(at: .now)?.condition ?? .clear
            Canvas { context, size in
                DaybreakScene(period: period, condition: condition).draw(in: &context, size: size)
            }
            .onChange(of: time.date) {
                if scenePhase == .active { weather.refreshIfNeeded() }
            }
        }
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { weather.refreshIfNeeded() }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum DaybreakPeriod {
    case dawn, day, dusk, night

    init(date: Date) {
        switch Calendar.autoupdatingCurrent.component(.hour, from: date) {
        case 5..<9: self = .dawn
        case 9..<17: self = .day
        case 17..<20: self = .dusk
        default: self = .night
        }
    }
}

private extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

private struct Palette {
    let haze, sky, light, peaks, hills, shore, forest, lake: Color

    init(_ period: DaybreakPeriod, _ condition: DaybreakCondition) {
        let base: (haze: Int, sky: Int, light: Int, peaks: Int, hills: Int, shore: Int, forest: Int, lake: Int)
        switch period {
        case .dawn:  base = (0xcdeeea, 0xffedcd, 0xffbd54, 0x93cdbf, 0x57aa98, 0x167b70, 0x104f4b, 0xb4e8da)
        case .day:   base = (0xc7eafe, 0x99d7fb, 0xffce4f, 0x89bfd3, 0x59b2ad, 0x24887b, 0x114f4e, 0xace2ee)
        case .dusk:  base = (0xffdac5, 0xf7b3a7, 0xff8950, 0xce99a4, 0xa57991, 0x735d80, 0x403855, 0xffd3bc)
        case .night: base = (0xc1d7ea, 0x182c4b, 0xfff2c6, 0x50698d, 0x354f71, 0x223a5b, 0x0c2039, 0x57799c)
        }
        // Keep a trace of the hour's color behind overcast skies.
        func tint(_ rgb: Int, toward gray: Int, snow: Int) -> Color {
            let color = Color(rgb: rgb)
            guard condition != .clear else { return color }
            let isSnow = condition == .snow
            let amount = period == .night ? 0.12 : (condition == .cloudy ? 0.65 : 0.86)
            return color.mix(with: Color(rgb: isSnow ? snow : gray), by: amount)
        }
        haze = tint(base.haze, toward: 0xd2e1e9, snow: 0xdce9f6)
        sky = tint(base.sky, toward: 0xa5becc, snow: 0xbfd7e8)
        light = Color(rgb: base.light)
        peaks = tint(base.peaks, toward: 0x91aabc, snow: 0xdcebf5)
        hills = tint(base.hills, toward: 0x658da0, snow: 0xaac8d9)
        shore = tint(base.shore, toward: 0x406b7d, snow: 0x6890a9)
        forest = tint(base.forest, toward: 0x23475a, snow: 0x31516a)
        lake = tint(base.lake, toward: 0xbad5df, snow: 0xddeef9)
    }
}

/// The land spans the full 390 × 160 artboard. Small motifs scale uniformly
/// around their anchors so that the sun stays circular even in a wide window.
struct DaybreakScene {
    let period: DaybreakPeriod
    let condition: DaybreakCondition

    func draw(in context: inout GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let sx = size.width / 390, sy = size.height / 160
        context.scaleBy(x: sx, y: sy)
        let colors = Palette(period, condition)
        let sky = Gradient(stops: [
            .init(color: colors.haze, location: 0.46),
            .init(color: colors.sky, location: 0.73),
        ])
        context.fill(Path(CGRect(x: 0, y: 0, width: 390, height: 160)),
                     with: .linearGradient(sky, startPoint: .zero, endPoint: CGPoint(x: 390, y: 0)))

        func motif(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat = 1) -> GraphicsContext {
            var local = context
            local.translateBy(x: x, y: y)
            local.scaleBy(x: scale * min(1, sy / sx), y: scale * min(1, sx / sy))
            return local
        }

        if condition == .clear {
            let altitude: CGFloat
            switch period {
            case .dawn: altitude = 80
            case .day: altitude = 55
            case .dusk: altitude = 91
            case .night: altitude = 60
            }
            var disk = Path(ellipseIn: CGRect(x: -31, y: -31, width: 62, height: 62))
            if period == .night {
                disk = disk.subtracting(Path(ellipseIn: CGRect(x: -16, y: -38, width: 56, height: 56)))
                for (x, y) in [(221, 19), (243, 37), (221, 64), (301, 21), (318, 46), (372, 53), (290, 68)] {
                    motif(CGFloat(x), CGFloat(y)).fill(
                        Path(ellipseIn: CGRect(x: -1.3, y: -1.3, width: 2.6, height: 2.6)), with: .color(.white))
                }
            }
            motif(277, altitude).fill(disk, with: .color(colors.light))
        }

        let cloud = period == .night ? colors.peaks : Color.white.opacity(0.88)
        drawCloud(in: motif(328, 67, 0.91), color: cloud)
        if condition != .clear {
            drawCloud(in: motif(295, 54, 1.52), color: cloud.opacity(0.7))
            drawCloud(in: motif(243, 69, 1.22), color: cloud)
        }
        if period != .night && condition != .rain && condition != .snow {
            var wings = Path()
            wings.move(to: CGPoint(x: -9, y: -4))
            wings.addQuadCurve(to: .zero, control: CGPoint(x: -3, y: -5))
            wings.addQuadCurve(to: CGPoint(x: 9, y: -5), control: CGPoint(x: 3, y: -6))
            for bird in [motif(207, 36), motif(229, 25, 0.72), motif(223, 49, 0.6)] {
                bird.stroke(wings, with: .color(colors.forest), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            }
        }

        drawValley(in: context, colors: colors)
        for (x, y, height) in [(147, 147, 32), (161, 148, 21), (310, 149, 26),
                               (327, 144, 41), (343, 136, 26), (358, 134, 67), (382, 129, 40)] {
            let tree = motif(CGFloat(x), CGFloat(y), CGFloat(height) / 40)
            tree.fill(Self.pine, with: .color(colors.forest))
        }
        if condition == .rain || condition == .snow {
            var drops = context
            drops.scaleBy(x: sy / sx, y: 1)
            drawPrecipitation(in: drops, width: size.width / sy, colors: colors)
        }
    }

    private func drawCloud(in context: GraphicsContext, color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: -36, y: 0))
        path.addQuadCurve(to: CGPoint(x: -22, y: -7), control: CGPoint(x: -32, y: -9))
        path.addCurve(to: CGPoint(x: 10, y: -13), control1: CGPoint(x: -18, y: -24),
                      control2: CGPoint(x: 0, y: -26))
        path.addQuadCurve(to: CGPoint(x: 23, y: -6), control: CGPoint(x: 20, y: -14))
        path.addQuadCurve(to: CGPoint(x: 36, y: 0), control: CGPoint(x: 32, y: -7))
        context.fill(path, with: .color(color))
    }

    private static let pine = polygon([
        (0,-40), (6,-25), (3,-26), (8,-14), (4,-15), (9,-5), (1,-6),
        (1,0), (-1,0), (-1,-6), (-9,-5), (-4,-15), (-8,-14), (-3,-26), (-6,-25)
    ])

    private static func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
    }

    private func drawValley(in context: GraphicsContext, colors: Palette) {
        func fill(_ color: Color, _ points: [(CGFloat, CGFloat)]) {
            context.fill(Self.polygon(points), with: .color(color))
        }
        fill(colors.peaks, [
            (0,149), (78,119), (109,127), (151,114), (169,119), (198,102), (209,104),
            (239,77), (264,98), (277,92), (294,104), (333,75), (355,90), (390,71), (390,160), (0,160)
        ])
        fill(colors.hills.opacity(0.46), [(239,77), (264,98), (277,92), (260,114), (224,118), (246,95)])
        fill(colors.hills.opacity(0.46), [(333,75), (355,90), (390,71), (390,117), (313,117), (339,91)])
        let frost = Color.white.opacity(condition == .snow ? 0.95 : 0.42)
        fill(frost, [(222,92.3), (239,77), (254,89.6), (242,86), (236,91), (235,87)])
        fill(frost, [(314,89.2), (333,75), (349,86), (337,83), (331,87), (329,83)])
        fill(colors.hills, [
            (0,148), (80,128), (118,139), (164,123), (185,126), (224,107), (264,119),
            (290,111), (323,113), (390,91), (390,160), (0,160)
        ])
        fill(colors.lake, [(200,122), (390,122), (390,160), (130,160)])
        fill(colors.hills.opacity(0.26), [(226,122), (264,122), (256,127), (236,125)])
        fill(colors.hills.opacity(0.26), [(288,122), (333,122), (299,131), (266,129)])

        let glint = condition == .clear ? colors.light : Color.white.opacity(0.6)
        var reflection = Path()
        for (x, y, length) in [(264,126,25), (273,131,10), (251,137,27), (266,143,9), (243,150,18)] {
            reflection.move(to: CGPoint(x: x, y: y))
            reflection.addLine(to: CGPoint(x: x + length, y: y))
        }
        context.stroke(reflection, with: .color(glint), style: StrokeStyle(lineWidth: 2, lineCap: .round))

        // Interlocking headlands leave a winding channel open to the horizon.
        fill(colors.shore, [
            (0,151), (62,142), (120,121), (162,131), (202,118), (250,126), (215,132),
            (183,144), (156,160), (0,160)
        ])
        fill(colors.shore, [
            (390,99), (356,108), (297,125), (328,131), (262,155), (259,160), (390,160)
        ])
        fill(colors.forest, [(0,160), (46,148), (88,140), (145,143), (195,152), (226,160)])
        fill(colors.forest, [(230,160), (302,146), (339,132), (390,118), (390,160)])
    }

    private func drawPrecipitation(in context: GraphicsContext, width: CGFloat, colors: Palette) {
        // A deterministic scatter avoids flicker when the clock or a task changes.
        var marks = Path()
        for row in 0..<7 {
            for column in 0..<Int(width / 42) {
                let seed = (row * 13 + column * 7 + row * column) % 17
                let x = width * 0.5 + CGFloat(column * 21 + seed)
                let y = CGFloat(59 + row * 15 + seed % 9)
                if condition == .snow {
                    let d: CGFloat = seed.isMultiple(of: 3) ? 4 : 2.6
                    marks.addEllipse(in: CGRect(x: x, y: y, width: d, height: d))
                } else {
                    marks.move(to: CGPoint(x: x, y: y))
                    marks.addLine(to: CGPoint(x: x - 3, y: y + 7))
                }
            }
        }
        if condition == .snow {
            context.fill(marks, with: .color(.white))
        } else {
            let rain = period == .night ? Color.white : colors.forest
            context.stroke(marks, with: .color(rain.opacity(0.42)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
    }
}
