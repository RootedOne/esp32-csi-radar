//
//  SubcarrierAmplitudeGraphView.swift
//  CSIRadar
//
//  Real-Time 64-OFDM Subcarrier Amplitude Spectrum & Baseline Envelope
//  Conforms to TASK-05 specifications.
//

import SwiftUI

/// Real-time bar and envelope graph displaying 64 OFDM subcarrier channel frequency response (|H_k|).
public struct SubcarrierAmplitudeGraphView: View {
    @ObservedObject public var viewModel: RadarSweepViewModel

    public init(viewModel: RadarSweepViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 8) {
            headerBar

            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height
                let paddingBottom: CGFloat = 24
                let plotHeight = max(10, height - paddingBottom)

                ZStack {
                    // Dark background with subtle grid lines
                    RadarTheme.background
                        .cornerRadius(8)

                    // Amplitude grid lines (25%, 50%, 75%, 100%)
                    amplitudeGridLines(width: width, height: plotHeight)

                    Canvas { context, _ in
                        guard width > 10, plotHeight > 10 else { return }

                        let count = viewModel.amplitudes.count
                        guard count > 0 else { return }

                        // Dynamic scale: adapts to either unit-normalized (0..0.25) or raw ADC (0..100+) amplitudes
                        let observedMax = max(viewModel.amplitudes.max() ?? 0.0, viewModel.baselineUpperBound.max() ?? 0.0)
                        let maxAmpValue: Float = (observedMax > 2.0) ? max(100.0, observedMax * 1.1) : max(0.25, observedMax * 1.25)
                        let barSpacing: CGFloat = 1.5
                        let totalSpacing = barSpacing * CGFloat(count - 1)
                        let barWidth = max(2.0, (width - totalSpacing) / CGFloat(count))

                        // 1. Draw Baseline Shaded Envelope (mu_k +/- 2*sigma_k)
                        drawBaselineEnvelope(
                            context: context,
                            width: width,
                            plotHeight: plotHeight,
                            maxAmp: maxAmpValue,
                            count: count,
                            barWidth: barWidth,
                            barSpacing: barSpacing
                        )

                        // 2. Draw 64 Subcarrier Amplitude Bars
                        drawSubcarrierBars(
                            context: context,
                            plotHeight: plotHeight,
                            maxAmp: maxAmpValue,
                            count: count,
                            barWidth: barWidth,
                            barSpacing: barSpacing
                        )
                    }

                    // Bottom Frequency Index Labels (-32, -21, -7, 0, +7, +21, +31)
                    subcarrierIndexLabels(width: width, height: height, plotHeight: plotHeight)
                }
            }

            legendBar
        }
        .padding(12)
        .background(RadarTheme.background)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(RadarTheme.gridHighlight.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Canvas Drawing Routines

    private func drawBaselineEnvelope(
        context: GraphicsContext,
        width: CGFloat,
        plotHeight: CGFloat,
        maxAmp: Float,
        count: Int,
        barWidth: CGFloat,
        barSpacing: CGFloat
    ) {
        guard viewModel.isCalibrated,
              viewModel.baselineMean.count == count,
              viewModel.baselineUpperBound.count == count,
              viewModel.baselineLowerBound.count == count else {
            return
        }

        var upperPath = Path()
        var lowerPath = Path()

        for i in 0..<count {
            let x = CGFloat(i) * (barWidth + barSpacing) + (barWidth / 2.0)
            let upperNorm = CGFloat(viewModel.baselineUpperBound[i] / maxAmp)
            let lowerNorm = CGFloat(viewModel.baselineLowerBound[i] / maxAmp)

            let yUpper = plotHeight * (1.0 - min(1.0, max(0.0, upperNorm)))
            let yLower = plotHeight * (1.0 - min(1.0, max(0.0, lowerNorm)))

            if i == 0 {
                upperPath.move(to: CGPoint(x: x, y: yUpper))
                lowerPath.move(to: CGPoint(x: x, y: yLower))
            } else {
                upperPath.addLine(to: CGPoint(x: x, y: yUpper))
                lowerPath.addLine(to: CGPoint(x: x, y: yLower))
            }
        }

        // Create closed polygon between upper and lower envelope
        var envelopeArea = upperPath
        for i in (0..<count).reversed() {
            let x = CGFloat(i) * (barWidth + barSpacing) + (barWidth / 2.0)
            let lowerNorm = CGFloat(viewModel.baselineLowerBound[i] / maxAmp)
            let yLower = plotHeight * (1.0 - min(1.0, max(0.0, lowerNorm)))
            envelopeArea.addLine(to: CGPoint(x: x, y: yLower))
        }
        envelopeArea.closeSubpath()

        // Shaded envelope fill
        context.fill(envelopeArea, with: .color(RadarTheme.beamCyan.opacity(0.12)))

        // Dashed baseline mean line
        var meanLine = Path()
        for i in 0..<count {
            let x = CGFloat(i) * (barWidth + barSpacing) + (barWidth / 2.0)
            let meanNorm = CGFloat(viewModel.baselineMean[i] / maxAmp)
            let yMean = plotHeight * (1.0 - min(1.0, max(0.0, meanNorm)))

            if i == 0 {
                meanLine.move(to: CGPoint(x: x, y: yMean))
            } else {
                meanLine.addLine(to: CGPoint(x: x, y: yMean))
            }
        }
        context.stroke(
            meanLine,
            with: .color(RadarTheme.beamCyan.opacity(0.6)),
            style: StrokeStyle(lineWidth: 1.0, dash: [3, 3])
        )
    }

    private func drawSubcarrierBars(
        context: GraphicsContext,
        plotHeight: CGFloat,
        maxAmp: Float,
        count: Int,
        barWidth: CGFloat,
        barSpacing: CGFloat
    ) {
        for i in 0..<count {
            let amp = viewModel.amplitudes[i]
            let normAmp = CGFloat(amp / maxAmp)
            let barH = max(1.0, plotHeight * min(1.0, max(0.0, normAmp)))
            let x = CGFloat(i) * (barWidth + barSpacing)
            let y = plotHeight - barH

            let rect = CGRect(x: x, y: y, width: barWidth, height: barH)
            let classification = RadarSweepViewModel.classifySubcarrier(index: i)

            let barColor: Color
            switch classification {
            case .activeData:
                barColor = RadarTheme.beamCyan
            case .pilot:
                barColor = Color(red: 255 / 255, green: 179 / 255, blue: 0 / 255) // Amber #FFB300
            case .nullGuardOrDC:
                barColor = Color.gray.opacity(0.20) // Dimmed null/guard/DC
            }

            // Fill bar with subtle top highlight
            context.fill(Path(roundedRect: rect, cornerRadius: 1.0), with: .color(barColor))

            // Bright cap at top of active/pilot bars
            if classification != .nullGuardOrDC && barH > 3 {
                let capRect = CGRect(x: x, y: y, width: barWidth, height: 2.0)
                context.fill(Path(capRect), with: .color(Color.white.opacity(0.85)))
            }
        }
    }

    // MARK: - UI Components

    private func amplitudeGridLines(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<4) { idx in
                Divider()
                    .background(RadarTheme.grid.opacity(0.3))
                if idx < 3 { Spacer() }
            }
        }
        .frame(height: height)
    }

    private func subcarrierIndexLabels(width: CGFloat, height: CGFloat, plotHeight: CGFloat) -> some View {
        let keyIndices: [(idx: Int, label: String)] = [
            (0, "-32"),
            (11, "-21(P)"),
            (25, "-7(P)"),
            (32, "0(DC)"),
            (39, "+7(P)"),
            (53, "+21(P)"),
            (63, "+31")
        ]

        let count = 64
        let barSpacing: CGFloat = 1.5
        let totalSpacing = barSpacing * CGFloat(count - 1)
        let barWidth = max(2.0, (width - totalSpacing) / CGFloat(count))

        return ForEach(keyIndices, id: \.idx) { item in
            let posX = CGFloat(item.idx) * (barWidth + barSpacing) + (barWidth / 2.0)
            Text(item.label)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(item.idx == 32 ? Color.gray : (item.label.contains("P") ? Color.orange : RadarTheme.beamCyan.opacity(0.7)))
                .position(x: posX, y: plotHeight + 12)
        }
    }

    private var headerBar: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundColor(RadarTheme.beamCyan)
                    .font(.system(size: 11))
                Text("SUBCARRIER SPECTRUM (|H_k|)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }

            Spacer()

            let peakAmp = viewModel.amplitudes.max() ?? 0.0
            Text(String(format: "PEAK: %.1f | N=64", peakAmp))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(RadarTheme.beamCyan)
        }
    }

    private var legendBar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(RadarTheme.beamCyan)
                    .frame(width: 10, height: 8)
                Text("Active Data")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(Color.gray)
            }

            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 255 / 255, green: 179 / 255, blue: 0 / 255))
                    .frame(width: 10, height: 8)
                Text("Pilot (-21, -7, +7, +21)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(Color.gray)
            }

            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.gray.opacity(0.35))
                    .frame(width: 10, height: 8)
                Text("Null / DC")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(Color.gray)
            }

            Spacer()

            HStack(spacing: 4) {
                Rectangle()
                    .stroke(RadarTheme.beamCyan, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .frame(width: 12, height: 6)
                Text("Baseline (μ ± 2σ)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(viewModel.isCalibrated ? RadarTheme.beamCyan : Color.gray)
            }
        }
    }
}
