//
//  VarianceHistoryGraphView.swift
//  CSIRadar
//
//  Scrolling 15-Second Subcarrier Motion Variance History & Presence State Tint
//  Conforms to TASK-05 specifications.
//

import SwiftUI

/// Scrolling time-series chart of rolling subcarrier variance over the past 15 seconds.
public struct VarianceHistoryGraphView: View {
    @ObservedObject public var viewModel: RadarSweepViewModel

    public init(viewModel: RadarSweepViewModel) {
        self.viewModel = viewModel
    }

    /// Dynamic background tint shifting smoothly with PresenceState:
    /// - empty -> soft dark cyan
    /// - occupiedStatic -> soft warm amber
    /// - motionActive -> vibrant orange/red
    private var stateBackgroundTint: Color {
        switch viewModel.presenceState {
        case .empty:
            return Color(red: 0 / 255, green: 180 / 255, blue: 216 / 255).opacity(0.08)
        case .occupiedStatic:
            return Color(red: 255 / 255, green: 160 / 255, blue: 0 / 255).opacity(0.12)
        case .motionActive:
            return Color(red: 230 / 255, green: 57 / 255, blue: 70 / 255).opacity(0.20)
        }
    }

    private var stateBadgeColor: Color {
        switch viewModel.presenceState {
        case .empty:
            return RadarTheme.beamCyan
        case .occupiedStatic:
            return Color(red: 255 / 255, green: 179 / 255, blue: 0 / 255)
        case .motionActive:
            return Color(red: 255 / 255, green: 68 / 255, blue: 68 / 255)
        }
    }

    public var body: some View {
        VStack(spacing: 8) {
            headerBar

            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let paddingBottom: CGFloat = 20
                let plotHeight = max(10, height - paddingBottom)

                ZStack {
                    // Responsive room state tint
                    stateBackgroundTint
                        .cornerRadius(8)
                        .animation(.easeInOut(duration: 0.35), value: viewModel.presenceState)

                    // Subtle time grid lines (-15s, -10s, -5s, Now)
                    timeGridLines(width: width, height: plotHeight)

                    Canvas { context, _ in
                        guard width > 10, plotHeight > 10 else { return }

                        let points = viewModel.varianceHistory
                        let now = Date()
                        let timeWindow: TimeInterval = 15.0 // 15 seconds

                        // Determine vertical variance range: at least 1.5x motion threshold (e.g. 4.5)
                        var maxVar: Float = max(viewModel.motionThreshold * 1.5, 5.0)
                        if let highestPoint = points.map(\.variance).max(), highestPoint > maxVar {
                            maxVar = highestPoint * 1.15
                        }

                        // 1. Draw Motion Trigger Threshold Line (Threshold_motion)
                        drawThresholdLine(
                            context: context,
                            width: width,
                            plotHeight: plotHeight,
                            threshold: viewModel.motionThreshold,
                            maxVar: maxVar
                        )

                        // 2. Draw Rolling Variance Area and Trace
                        drawVarianceCurve(
                            context: context,
                            width: width,
                            plotHeight: plotHeight,
                            points: points,
                            now: now,
                            timeWindow: timeWindow,
                            maxVar: maxVar
                        )
                    }

                    // Motion threshold label on graph
                    thresholdOverlayBadge(width: width, plotHeight: plotHeight)

                    // Horizontal Time Labels (-15s, -10s, -5s, 0s)
                    timeLabels(width: width, height: height, plotHeight: plotHeight)
                }
            }

            footerBar
        }
        .padding(12)
        .background(RadarTheme.background)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(stateBadgeColor.opacity(0.35), lineWidth: 1)
                .animation(.easeInOut(duration: 0.35), value: viewModel.presenceState)
        )
    }

    // MARK: - Canvas Drawing Routines

    private func drawThresholdLine(
        context: GraphicsContext,
        width: CGFloat,
        plotHeight: CGFloat,
        threshold: Float,
        maxVar: Float
    ) {
        let normY = CGFloat(threshold / maxVar)
        let yPos = plotHeight * (1.0 - min(1.0, max(0.0, normY)))

        var line = Path()
        line.move(to: CGPoint(x: 0, y: yPos))
        line.addLine(to: CGPoint(x: width, y: yPos))

        context.stroke(
            line,
            with: .color(Color(red: 255 / 255, green: 80 / 255, blue: 80 / 255).opacity(0.85)),
            style: StrokeStyle(lineWidth: 1.2, dash: [4, 4])
        )
    }

    private func drawVarianceCurve(
        context: GraphicsContext,
        width: CGFloat,
        plotHeight: CGFloat,
        points: [VarianceHistoryPoint],
        now: Date,
        timeWindow: TimeInterval,
        maxVar: Float
    ) {
        guard points.count >= 2 else { return }

        var curvePath = Path()
        var areaPath = Path()

        var firstPoint = true
        var lastX: CGFloat = 0

        for pt in points {
            let age = now.timeIntervalSince(pt.timestamp)
            guard age <= timeWindow && age >= 0 else { continue }

            // Map age [timeWindow -> 0] to x [0 -> width]
            let xNorm = 1.0 - (age / timeWindow)
            let x = width * CGFloat(xNorm)
            let yNorm = CGFloat(pt.variance / maxVar)
            let y = plotHeight * (1.0 - min(1.0, max(0.0, yNorm)))

            if firstPoint {
                curvePath.move(to: CGPoint(x: x, y: y))
                areaPath.move(to: CGPoint(x: x, y: plotHeight))
                areaPath.addLine(to: CGPoint(x: x, y: y))
                firstPoint = false
            } else {
                curvePath.addLine(to: CGPoint(x: x, y: y))
                areaPath.addLine(to: CGPoint(x: x, y: y))
            }
            lastX = x
        }

        guard !firstPoint else { return }

        // Close area path along bottom
        areaPath.addLine(to: CGPoint(x: lastX, y: plotHeight))
        areaPath.closeSubpath()

        // Gradient fill under variance curve
        let gradientColor = viewModel.presenceState == .motionActive ?
            Color(red: 255 / 255, green: 70 / 255, blue: 50 / 255) :
            (viewModel.presenceState == .occupiedStatic ? Color.orange : RadarTheme.beamCyan)

        context.fill(
            areaPath,
            with: .color(gradientColor.opacity(0.20))
        )

        // Glowing stroke line
        context.stroke(
            curvePath,
            with: .color(gradientColor),
            lineWidth: 2.0
        )
    }

    // MARK: - UI Grid & Labels

    private func timeGridLines(width: CGFloat, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<4) { idx in
                Divider()
                    .background(RadarTheme.grid.opacity(0.25))
                if idx < 3 { Spacer() }
            }
        }
        .frame(height: height)
    }

    private func thresholdOverlayBadge(width: CGFloat, plotHeight: CGFloat) -> some View {
        var maxVar: Float = max(viewModel.motionThreshold * 1.5, 5.0)
        if let highest = viewModel.varianceHistory.map(\.variance).max(), highest > maxVar {
            maxVar = highest * 1.15
        }
        let normY = CGFloat(viewModel.motionThreshold / maxVar)
        let yPos = plotHeight * (1.0 - min(1.0, max(0.0, normY)))

        return HStack {
            Spacer()
            Text(String(format: "THRESHOLD: %.1f", viewModel.motionThreshold))
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(Color(red: 255 / 255, green: 100 / 255, blue: 100 / 255))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.black.opacity(0.6))
                .cornerRadius(3)
                .padding(.trailing, 6)
        }
        .position(x: width / 2, y: max(10, yPos - 8))
    }

    private func timeLabels(width: CGFloat, height: CGFloat, plotHeight: CGFloat) -> some View {
        let labels: [(frac: CGFloat, text: String)] = [
            (0.00, "-15s"),
            (0.33, "-10s"),
            (0.66, "-5s"),
            (1.00, "NOW")
        ]

        return ForEach(labels, id: \.text) { item in
            let posX = width * item.frac
            Text(item.text)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundColor(Color.gray)
                .position(x: min(max(posX, 14), width - 14), y: plotHeight + 10)
        }
    }

    private var headerBar: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(stateBadgeColor)
                    .frame(width: 8, height: 8)
                Text("VARIANCE HISTORY (15s)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }

            Spacer()

            Text(viewModel.presenceState.rawValue.uppercased())
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(stateBadgeColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(stateBadgeColor.opacity(0.18))
                .cornerRadius(4)
        }
    }

    private var footerBar: some View {
        HStack {
            Text(String(format: "VAR_NORM: %.2f", viewModel.currentMotionMetric))
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(viewModel.currentMotionMetric > viewModel.motionThreshold ? Color.red : RadarTheme.beamCyan)

            Spacer()

            Text(String(format: "SHIFT: %.3f (TH: %.2f)", viewModel.currentOccupancyMetric, viewModel.occupancyThreshold))
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundColor(Color.gray)
        }
    }
}
