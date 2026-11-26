//
//  RadarSweepView.swift
//  CSIRadar
//
//  Stylized Proximity / Activity Radar Sweep Canvas (Plan Position Indicator)
//  Conforms to TASK-05 specifications.
//

import SwiftUI

/// Dark sci-fi theme colors for the radar display.
public enum RadarTheme {
    public static let background = Color(red: 11 / 255, green: 15 / 255, blue: 25 / 255) // #0B0F19
    public static let grid = Color(red: 0 / 255, green: 229 / 255, blue: 255 / 255).opacity(0.22) // Cyan grid
    public static let gridHighlight = Color(red: 0 / 255, green: 229 / 255, blue: 255 / 255).opacity(0.45)
    public static let phosphorGreen = Color(red: 0 / 255, green: 255 / 255, blue: 102 / 255) // #00FF66
    public static let beamCyan = Color(red: 0 / 255, green: 229 / 255, blue: 255 / 255) // #00E5FF
    public static let blipActive = Color(red: 0 / 255, green: 255 / 255, blue: 136 / 255) // Bright phosphor
    public static let blipIntense = Color(red: 255 / 255, green: 102 / 255, blue: 0 / 255) // Amber/orange
    public static let bezel = Color(red: 20 / 255, green: 30 / 255, blue: 45 / 255)
}

/// Stylized Plan Position Indicator (PPI) circular radar sweep display.
public struct RadarSweepView: View {
    @ObservedObject public var viewModel: RadarSweepViewModel

    public init(viewModel: RadarSweepViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        TimelineView(.animation) { _ in
            GeometryReader { geometry in
                let size = min(geometry.size.width, geometry.size.height)
                let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                let maxRadius = (size / 2) - 24

                ZStack {
                    // Deep dark sci-fi background
                    RadarTheme.background
                        .ignoresSafeArea()

                    // Radar Canvas Drawing (Grid, Beam, Phosphor Trail, Blips)
                    Canvas { context, _ in
                        guard maxRadius > 20 else { return }

                        // 1. Draw Range Rings & Azimuth Crosshairs
                        drawRadarGrid(context: context, center: center, maxRadius: maxRadius)

                        // 2. Draw Phosphor Decay Trail (120-degree exponential alpha decay)
                        drawPhosphorTrail(
                            context: context,
                            center: center,
                            maxRadius: maxRadius,
                            sweepAngle: viewModel.sweepAngle
                        )

                        // 3. Draw Rotating Sweep Beam Line
                        drawSweepBeam(
                            context: context,
                            center: center,
                            maxRadius: maxRadius,
                            sweepAngle: viewModel.sweepAngle
                        )

                        // 4. Draw Persistent Activity Blips
                        drawRadarBlips(
                            context: context,
                            center: center,
                            maxRadius: maxRadius,
                            blips: viewModel.blips
                        )

                        // 5. Draw Center Transceiver Hub
                        drawCenterHub(context: context, center: center)
                    }

                    // Range Ring Distance Labels (1m, 2m, 3m, 4m)
                    rangeRingLabels(center: center, maxRadius: maxRadius)

                    // Outer Azimuth Degree Numbers
                    azimuthDegreeLabels(center: center, maxRadius: maxRadius)

                    // Top & Bottom Status Overlays
                    VStack {
                        radarHeader
                        Spacer()
                        radarFooter
                    }
                    .padding(14)
                }
            }
        }
        .aspectRatio(1.0, contentMode: .fit)
    }

    // MARK: - Canvas Drawing Routines

    private func drawRadarGrid(context: GraphicsContext, center: CGPoint, maxRadius: CGFloat) {
        // Outer Bezel Ring
        var outerRing = Path()
        outerRing.addArc(center: center, radius: maxRadius, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
        context.stroke(outerRing, with: .color(RadarTheme.gridHighlight), lineWidth: 1.5)

        // Concentric Distance Range Rings: 1m (25%), 2m (50%), 3m (75%), 4m (100%)
        let ringFractions: [CGFloat] = [0.25, 0.50, 0.75, 1.00]
        for fraction in ringFractions {
            let r = maxRadius * fraction
            var ring = Path()
            ring.addArc(center: center, radius: r, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
            context.stroke(
                ring,
                with: .color(fraction == 1.0 ? RadarTheme.gridHighlight : RadarTheme.grid),
                style: StrokeStyle(lineWidth: 1.0, dash: fraction == 1.0 ? [] : [4, 4])
            )
        }

        // Crosshairs: Horizontal and Vertical Center Axes
        var crosshairs = Path()
        crosshairs.move(to: CGPoint(x: center.x - maxRadius, y: center.y))
        crosshairs.addLine(to: CGPoint(x: center.x + maxRadius, y: center.y))
        crosshairs.move(to: CGPoint(x: center.x, y: center.y - maxRadius))
        crosshairs.addLine(to: CGPoint(x: center.x, y: center.y + maxRadius))
        context.stroke(crosshairs, with: .color(RadarTheme.grid.opacity(0.8)), lineWidth: 1.0)

        // 30-Degree Azimuth Radial Guide Lines
        for deg in stride(from: 0, to: 360, by: 30) {
            let rad = Double(deg) * .pi / 180.0
            let endX = center.x + maxRadius * CGFloat(cos(rad))
            let endY = center.y + maxRadius * CGFloat(sin(rad))

            var radial = Path()
            radial.move(to: center)
            radial.addLine(to: CGPoint(x: endX, y: endY))
            context.stroke(
                radial,
                with: .color(RadarTheme.grid.opacity(0.4)),
                style: StrokeStyle(lineWidth: 0.75, dash: [2, 6])
            )

            // Bezel tick marks
            let tickInner = maxRadius - 6
            let tickStartX = center.x + tickInner * CGFloat(cos(rad))
            let tickStartY = center.y + tickInner * CGFloat(sin(rad))
            var tick = Path()
            tick.move(to: CGPoint(x: tickStartX, y: tickStartY))
            tick.addLine(to: CGPoint(x: endX, y: endY))
            context.stroke(tick, with: .color(RadarTheme.gridHighlight), lineWidth: 1.5)
        }
    }

    private func drawPhosphorTrail(
        context: GraphicsContext,
        center: CGPoint,
        maxRadius: CGFloat,
        sweepAngle: Double
    ) {
        // Render 36 discrete fan segments spanning 120 degrees (2*pi/3 rad) trailing the beam
        let trailSpan = 2.0 * Double.pi / 3.0 // 120 degrees
        let segments = 36
        let sliceRad = trailSpan / Double(segments)

        for i in 0..<segments {
            let t = Double(i) / Double(segments) // 0.0 (near beam head) to 1.0 (tail)
            // Exponential CRT phosphor decay curve
            let alpha = 0.38 * pow(1.0 - t, 2.2)

            let startRad = sweepAngle - Double(i + 1) * sliceRad
            let endRad = sweepAngle - Double(i) * sliceRad

            var sector = Path()
            sector.move(to: center)
            sector.addArc(
                center: center,
                radius: maxRadius,
                startAngle: .radians(startRad),
                endAngle: .radians(endRad),
                clockwise: false
            )
            sector.closeSubpath()

            context.fill(sector, with: .color(RadarTheme.phosphorGreen.opacity(alpha)))
        }
    }

    private func drawSweepBeam(
        context: GraphicsContext,
        center: CGPoint,
        maxRadius: CGFloat,
        sweepAngle: Double
    ) {
        let endPoint = CGPoint(
            x: center.x + maxRadius * CGFloat(cos(sweepAngle)),
            y: center.y + maxRadius * CGFloat(sin(sweepAngle))
        )

        // Outer glow
        var beamGlow = Path()
        beamGlow.move(to: center)
        beamGlow.addLine(to: endPoint)
        context.stroke(beamGlow, with: .color(RadarTheme.beamCyan.opacity(0.4)), lineWidth: 3.5)

        // Crisp beam core line
        var beamCore = Path()
        beamCore.move(to: center)
        beamCore.addLine(to: endPoint)
        context.stroke(beamCore, with: .color(RadarTheme.phosphorGreen), lineWidth: 1.5)

        // Tip dot
        let tipRect = CGRect(x: endPoint.x - 3, y: endPoint.y - 3, width: 6, height: 6)
        context.fill(Path(ellipseIn: tipRect), with: .color(Color.white))
    }

    private func drawRadarBlips(
        context: GraphicsContext,
        center: CGPoint,
        maxRadius: CGFloat,
        blips: [RadarBlip]
    ) {
        for blip in blips {
            let r = maxRadius * CGFloat(blip.distance)
            let blipX = center.x + r * CGFloat(cos(blip.angle))
            let blipY = center.y + r * CGFloat(sin(blip.angle))
            let blipPoint = CGPoint(x: blipX, y: blipY)

            let baseColor = blip.intensity > 0.6 ? RadarTheme.blipIntense : RadarTheme.blipActive
            let currentAlpha = blip.decay

            // 1. Expanding ripple wave when blip is newly detected
            if blip.decay > 0.4 {
                let rippleRadius = CGFloat(10.0 + (1.0 - blip.decay) * 20.0)
                let rippleRect = CGRect(
                    x: blipPoint.x - rippleRadius,
                    y: blipPoint.y - rippleRadius,
                    width: rippleRadius * 2,
                    height: rippleRadius * 2
                )
                context.stroke(
                    Path(ellipseIn: rippleRect),
                    with: .color(baseColor.opacity(0.5 * currentAlpha)),
                    lineWidth: 1.0
                )
            }

            // 2. Outer luminous halo
            let haloRadius = CGFloat(8.0 + 8.0 * blip.intensity)
            let haloRect = CGRect(
                x: blipPoint.x - haloRadius,
                y: blipPoint.y - haloRadius,
                width: haloRadius * 2,
                height: haloRadius * 2
            )
            context.fill(Path(ellipseIn: haloRect), with: .color(baseColor.opacity(0.35 * currentAlpha)))

            // 3. Bright blip core
            let coreRadius = CGFloat(3.0 + 2.5 * blip.intensity)
            let coreRect = CGRect(
                x: blipPoint.x - coreRadius,
                y: blipPoint.y - coreRadius,
                width: coreRadius * 2,
                height: coreRadius * 2
            )
            context.fill(Path(ellipseIn: coreRect), with: .color(Color.white.opacity(0.9 * currentAlpha)))
        }
    }

    private func drawCenterHub(context: GraphicsContext, center: CGPoint) {
        // Transceiver antenna center hub
        let hubGlow = CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16)
        context.fill(Path(ellipseIn: hubGlow), with: .color(RadarTheme.beamCyan.opacity(0.3)))

        let hubCore = CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)
        context.fill(Path(ellipseIn: hubCore), with: .color(RadarTheme.phosphorGreen))

        let hubCenter = CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
        context.fill(Path(ellipseIn: hubCenter), with: .color(Color.white))
    }

    // MARK: - Overlay Labels

    private func rangeRingLabels(center: CGPoint, maxRadius: CGFloat) -> some View {
        let ranges: [(dist: String, frac: CGFloat)] = [
            ("1.0m", 0.25),
            ("2.0m", 0.50),
            ("3.0m", 0.75),
            ("4.0m", 1.00)
        ]

        return ForEach(ranges, id: \.dist) { item in
            Text(item.dist)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(RadarTheme.beamCyan.opacity(0.65))
                .position(x: center.x + 16, y: center.y - maxRadius * item.frac + 6)
        }
    }

    private func azimuthDegreeLabels(center: CGPoint, maxRadius: CGFloat) -> some View {
        let degrees: [Int] = [0, 90, 180, 270]
        let labelRadius = maxRadius + 14

        return ForEach(degrees, id: \.self) { deg in
            let rad = Double(deg) * .pi / 180.0
            let posX = center.x + labelRadius * CGFloat(cos(rad))
            let posY = center.y + labelRadius * CGFloat(sin(rad))

            let labelText: String
            switch deg {
            case 0: labelText = "090°"
            case 90: labelText = "180°"
            case 180: labelText = "270°"
            case 270: labelText = "000°"
            default: labelText = "\(deg)°"
            }

            return Text(labelText)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(RadarTheme.beamCyan.opacity(0.5))
                .position(x: posX, y: posY)
        }
    }

    // MARK: - HUD Badges

    private var radarHeader: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.presenceState == .motionActive ? Color.red : RadarTheme.phosphorGreen)
                    .frame(width: 8, height: 8)
                Text("CSI PPI RADAR")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RadarTheme.bezel.opacity(0.85))
            .cornerRadius(6)

            Spacer()

            HStack(spacing: 8) {
                Text(String(format: "SWEEP: %.1fs", viewModel.sweepPeriod))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(RadarTheme.beamCyan)
                Text(String(format: "BLIPS: %d", viewModel.blips.count))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(viewModel.blips.isEmpty ? Color.gray : RadarTheme.phosphorGreen)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RadarTheme.bezel.opacity(0.85))
            .cornerRadius(6)
        }
    }

    private var radarFooter: some View {
        HStack {
            Text("SCALE: 4.0m CALIBRATED")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(Color.gray)

            Spacer()

            Text(viewModel.presenceState.rawValue.uppercased())
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(
                    viewModel.presenceState == .motionActive ? Color.red :
                    viewModel.presenceState == .occupiedStatic ? Color.orange : RadarTheme.beamCyan
                )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RadarTheme.bezel.opacity(0.85))
        .cornerRadius(6)
    }
}
