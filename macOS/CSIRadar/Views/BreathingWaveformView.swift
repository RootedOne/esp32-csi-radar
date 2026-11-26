//
//  BreathingWaveformView.swift
//  CSIRadar
//
//  Human Respiration Oscilloscope & Micro-Motion Waveform Monitor
//  Conforms to TASK-05 specifications.
//

import SwiftUI

/// Continuous scrolling oscilloscope trace of bandpass-filtered (0.15–0.50 Hz) breathing wave.
public struct BreathingWaveformView: View {
    @ObservedObject public var viewModel: RadarSweepViewModel

    public init(viewModel: RadarSweepViewModel) {
        self.viewModel = viewModel
    }

    private var statusBadgeColor: Color {
        if viewModel.presenceState == .motionActive {
            return Color.red
        } else if viewModel.breathingConfidence >= 40.0 {
            return RadarTheme.phosphorGreen
        } else if viewModel.presenceState == .occupiedStatic {
            return Color.orange
        } else {
            return RadarTheme.beamCyan
        }
    }

    public var body: some View {
        VStack(spacing: 10) {
            headerBar

            // Digital Readout Badges (RPM, Confidence Bar, Presence Badge)
            telemetryBadgeRow

            // Oscilloscope CRT Screen
            GeometryReader { geometry in
                let width = geometry.size.width
                let height = geometry.size.height

                ZStack {
                    // Oscilloscope screen background
                    RadarTheme.background
                        .cornerRadius(8)

                    // CRT Reticle Grid Lines
                    oscilloscopeGrid(width: width, height: height)

                    // Oscilloscope Trace & Peak Markers
                    Canvas { context, _ in
                        guard width > 10, height > 10 else { return }
                        let wave = viewModel.breathingWaveform
                        guard wave.count >= 2 else { return }

                        // Auto-scale vertical range around zero center line
                        let maxVal = wave.map { abs($0) }.max() ?? 1.0
                        let dynamicLimit = max(1.0, maxVal * 1.25)
                        let midY = height / 2.0

                        // 1. Draw Waveform Trace
                        var trace = Path()
                        let stepX = width / CGFloat(max(1, wave.count - 1))

                        for i in 0..<wave.count {
                            let x = CGFloat(i) * stepX
                            let normalizedY = CGFloat(wave[i] / dynamicLimit)
                            let y = midY - (normalizedY * (height * 0.42))

                            if i == 0 {
                                trace.move(to: CGPoint(x: x, y: y))
                            } else {
                                trace.addLine(to: CGPoint(x: x, y: y))
                            }
                        }

                        // Outer phosphor glow
                        context.stroke(
                            trace,
                            with: .color(RadarTheme.phosphorGreen.opacity(0.35)),
                            lineWidth: 3.5
                        )

                        // Crisp trace core line
                        context.stroke(
                            trace,
                            with: .color(RadarTheme.phosphorGreen),
                            lineWidth: 1.5
                        )

                        // 2. Draw Inhalation Crest & Exhalation Trough Peak Markers
                        for marker in viewModel.breathingPeaks {
                            guard marker.index < wave.count else { continue }
                            let x = CGFloat(marker.index) * stepX
                            let normalizedY = CGFloat(wave[marker.index] / dynamicLimit)
                            let y = midY - (normalizedY * (height * 0.42))
                            let markerPt = CGPoint(x: x, y: y)

                            if marker.isPeak {
                                // Inhalation peak: glowing cyan/green dot
                                let halo = CGRect(x: markerPt.x - 5, y: markerPt.y - 5, width: 10, height: 10)
                                context.fill(Path(ellipseIn: halo), with: .color(RadarTheme.beamCyan.opacity(0.4)))

                                let dot = CGRect(x: markerPt.x - 2.5, y: markerPt.y - 2.5, width: 5, height: 5)
                                context.fill(Path(ellipseIn: dot), with: .color(Color.white))
                            } else {
                                // Exhalation trough: subtle amber dot
                                let dot = CGRect(x: markerPt.x - 2, y: markerPt.y - 2, width: 4, height: 4)
                                context.fill(Path(ellipseIn: dot), with: .color(Color.orange.opacity(0.8)))
                            }
                        }
                    }

                    // Zero Center Reference Axis
                    centerReferenceLine(width: width, height: height)
                }
            }
            .frame(minHeight: 120)

            footerBar
        }
        .padding(12)
        .background(RadarTheme.background)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(RadarTheme.gridHighlight.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Telemetry Badges

    private var telemetryBadgeRow: some View {
        HStack(alignment: .center, spacing: 14) {
            // Big Bold RPM Readout
            VStack(alignment: .leading, spacing: 2) {
                Text("RESPIRATION RATE")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if viewModel.breathingRateBPM > 0 && viewModel.breathingConfidence > 20.0 {
                        Text(String(format: "%.1f", viewModel.breathingRateBPM))
                            .font(.system(size: 26, weight: .black, design: .monospaced))
                            .foregroundColor(RadarTheme.phosphorGreen)
                    } else {
                        Text("--.-")
                            .font(.system(size: 26, weight: .black, design: .monospaced))
                            .foregroundColor(Color.gray.opacity(0.5))
                    }
                    Text("BPM")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.gray)
                }
            }

            Spacer()

            // Confidence Progress Meter
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("CONFIDENCE")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.gray)
                    Spacer()
                    Text(String(format: "%.0f%%", viewModel.breathingConfidence))
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(viewModel.breathingConfidence >= 70 ? RadarTheme.phosphorGreen : RadarTheme.beamCyan)
                }

                GeometryReader { barGeo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.gray.opacity(0.2))
                            .frame(height: 6)

                        let fillWidth = barGeo.size.width * CGFloat(min(1.0, max(0.0, viewModel.breathingConfidence / 100.0)))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(
                                LinearGradient(
                                    colors: [RadarTheme.beamCyan, RadarTheme.phosphorGreen],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: fillWidth, height: 6)
                    }
                }
                .frame(width: 110, height: 6)
            }

            Spacer()

            // Presence Status Badge
            VStack(alignment: .trailing, spacing: 4) {
                Text("STATUS")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Text(viewModel.breathingStatusText)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(statusBadgeColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(statusBadgeColor.opacity(0.18))
                    .cornerRadius(4)
            }
        }
        .padding(.horizontal, 6)
    }

    // MARK: - Oscilloscope Grid & Reference

    private func oscilloscopeGrid(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            // Horizontal divisions (4 rows)
            VStack(spacing: 0) {
                ForEach(0..<4) { idx in
                    Divider()
                        .background(RadarTheme.grid.opacity(0.2))
                    if idx < 3 { Spacer() }
                }
            }
            // Vertical divisions (8 columns)
            HStack(spacing: 0) {
                ForEach(0..<8) { idx in
                    Divider()
                        .background(RadarTheme.grid.opacity(0.2))
                    if idx < 7 { Spacer() }
                }
            }
        }
    }

    private func centerReferenceLine(width: CGFloat, height: CGFloat) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: height / 2.0))
            path.addLine(to: CGPoint(x: width, y: height / 2.0))
        }
        .stroke(
            RadarTheme.gridHighlight.opacity(0.4),
            style: StrokeStyle(lineWidth: 0.8, dash: [4, 4])
        )
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "lungs.fill")
                    .foregroundColor(RadarTheme.phosphorGreen)
                    .font(.system(size: 11))
                Text("RESPIRATORY OSCILLOSCOPE (0.15–0.50 Hz)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }

            Spacer()

            if viewModel.dominantFrequencyHz > 0 {
                Text(String(format: "%.3f Hz", viewModel.dominantFrequencyHz))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(RadarTheme.beamCyan)
            }
        }
    }

    private var footerBar: some View {
        HStack {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 5, height: 5)
                    Text("Inhalation Peak")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(Color.gray)
                }
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 4, height: 4)
                    Text("Exhalation Trough")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(Color.gray)
                }
            }

            Spacer()

            Text("IIR BUTTERWORTH 4-POLE BPF")
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .foregroundColor(Color.gray.opacity(0.6))
        }
    }
}
