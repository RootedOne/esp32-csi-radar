//
//  ControlPanelView.swift
//  CSIRadar
//
//  Interactive Device Control Panel: Rate, Transport, Target IP, Calibration & Node Reboot
//  Conforms strictly to TASK-06 specifications.
//

import SwiftUI

public struct ControlPanelView: View {
    @ObservedObject public var viewModel: DashboardViewModel

    public init(viewModel: DashboardViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            // 1. Sampling Rate Selector & Fine Slider
            rateControlSection

            Divider()
                .background(RadarTheme.gridHighlight.opacity(0.3))

            // 2. Transport Mode Hot-Switching
            transportControlSection

            Divider()
                .background(RadarTheme.gridHighlight.opacity(0.3))

            // 3. Target IP Override & Auto-Gateway Revert
            targetIPSection

            Divider()
                .background(RadarTheme.gridHighlight.opacity(0.3))

            // 4. RF Detection Sensitivity Tuning
            sensitivityControlSection

            Divider()
                .background(RadarTheme.gridHighlight.opacity(0.3))

            // 5. Advanced Tier 1 DSP Pipeline
            advancedDSPSection

            Divider()
                .background(RadarTheme.gridHighlight.opacity(0.3))

            // 6. Calibration & Protected Node Reboot
            actionButtonsSection
        }
        .padding(14)
        .background(RadarTheme.background)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(RadarTheme.gridHighlight.opacity(0.35), lineWidth: 1)
        )
        .alert("Reboot Node Confirmation", isPresented: $viewModel.showRebootAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Reboot Node", role: .destructive) {
                Task {
                    try? await viewModel.dispatchReboot()
                }
            }
        } message: {
            Text("This will send a hardware reboot command (0xDEADBEEF) and restart the ESP32-C6 node. Continue?")
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.3")
                    .foregroundColor(RadarTheme.beamCyan)
                    .font(.system(size: 11))
                Text("SYSTEM CONTROL PANEL")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }

            Spacer()

            if viewModel.isCommandPending {
                HStack(spacing: 6) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: RadarTheme.beamCyan))
                        .scaleEffect(0.65)
                    Text(viewModel.pendingCommandDescription ?? "BUSY...")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RadarTheme.bezel)
                .cornerRadius(4)
            } else if let error = viewModel.lastErrorMessage {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(.red)
                    Text(error)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(.red)
                        .lineLimit(1)
                    Button {
                        viewModel.clearError()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.gray)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 1. Sampling Rate Control

    private var rateControlSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("CSI SAMPLING RATE")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
                Text("\(viewModel.selectedRate) Hz")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(RadarTheme.phosphorGreen)
            }

            Picker("Rate", selection: $viewModel.selectedRate) {
                Text("20 Hz (Normal)").tag(20)
                Text("50 Hz (High)").tag(50)
                Text("Max Perf (100 Hz)").tag(100)
            }
            .pickerStyle(.segmented)
            .disabled(viewModel.isCommandPending)
            .onChange(of: viewModel.selectedRate) { _, newRate in
                Task {
                    try? await viewModel.dispatchRate(UInt16(newRate))
                }
            }

            // Interactive continuous rate slider (1–100 Hz)
            HStack(spacing: 8) {
                Text("1 Hz")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.gray)

                Slider(
                    value: Binding(
                        get: { Double(viewModel.selectedRate) },
                        set: { viewModel.selectedRate = Int($0) }
                    ),
                    in: 1...100,
                    step: 1
                ) { editing in
                    if !editing {
                        Task {
                            try? await viewModel.dispatchRate(UInt16(viewModel.selectedRate))
                        }
                    }
                }
                .disabled(viewModel.isCommandPending)

                Text("100 Hz")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.gray)
            }
        }
    }

    // MARK: - 2. Transport Mode Selector

    private var transportControlSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ACTIVE TRANSPORT CHANNEL")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
                Text(viewModel.selectedTransport == .usb ? "USB SERIAL" : (viewModel.selectedTransport == .udp ? "WI-FI UDP" : "CONCURRENT BOTH"))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(RadarTheme.beamCyan)
            }

            Picker("Transport", selection: $viewModel.selectedTransport) {
                Text("USB Serial").tag(TransportMode.usb)
                Text("Wi-Fi UDP").tag(TransportMode.udp)
                Text("BOTH").tag(TransportMode.both)
            }
            .pickerStyle(.segmented)
            .disabled(viewModel.isCommandPending)
            .onChange(of: viewModel.selectedTransport) { _, newMode in
                Task {
                    try? await viewModel.dispatchTransport(newMode)
                }
            }
        }
    }

    // MARK: - 3. Target IP Management

    private var targetIPSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("DESTINATION IP TARGET")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
                Text(viewModel.targetMode == .autoGateway ? "[AUTO DHCP GW]" : "[MANUAL OVERRIDE]")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(viewModel.targetMode == .autoGateway ? RadarTheme.phosphorGreen : Color.orange)
            }

            HStack(spacing: 8) {
                TextField("e.g. 172.20.10.1", text: $viewModel.targetIPInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color.white)
                    .padding(6)
                    .background(RadarTheme.bezel)
                    .cornerRadius(5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(RadarTheme.gridHighlight.opacity(0.4), lineWidth: 1)
                    )
                    .disabled(viewModel.isCommandPending)

                Button {
                    Task {
                        try? await viewModel.dispatchTargetIP(viewModel.targetIPInput)
                    }
                } label: {
                    Text("Apply Static Target")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isValidIPv4(viewModel.targetIPInput) ? RadarTheme.beamCyan.opacity(0.35) : Color.gray.opacity(0.25))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(!isValidIPv4(viewModel.targetIPInput) || viewModel.isCommandPending)

                Button {
                    Task {
                        try? await viewModel.revertAutoGateway()
                    }
                } label: {
                    Text("Revert to Auto-Gateway")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(RadarTheme.phosphorGreen)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RadarTheme.phosphorGreen.opacity(0.18))
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isCommandPending)
            }
        }
    }

    // MARK: - 4. RF Detection Sensitivity Tuning

    private var sensitivityControlSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("DETECTION SENSITIVITY")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
                Text(String(format: "%.2fx (%@)", viewModel.sensitivity, viewModel.sensitivityPreset))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(RadarTheme.beamCyan)
            }

            // Quick Preset Selector
            Picker("Sensitivity", selection: Binding(
                get: {
                    if viewModel.sensitivity <= 0.75 { return 0 }
                    else if viewModel.sensitivity >= 1.5 { return 2 }
                    else { return 1 }
                },
                set: { val in
                    let presetVal: Double = (val == 0) ? 0.5 : ((val == 2) ? 2.0 : 1.0)
                    viewModel.setSensitivity(presetVal)
                }
            )) {
                Text("Low (0.5x)").tag(0)
                Text("Normal (1.0x)").tag(1)
                Text("High (2.0x)").tag(2)
            }
            .pickerStyle(.segmented)

            // Fine continuous slider (0.25x to 3.0x)
            HStack(spacing: 8) {
                Text("0.25x")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.gray)

                Slider(
                    value: Binding(
                        get: { viewModel.sensitivity },
                        set: { viewModel.setSensitivity($0) }
                    ),
                    in: 0.25...3.0,
                    step: 0.05
                )

                Text("3.0x")
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.gray)
            }
        }
    }

    // MARK: - 5. Advanced Tier 1 DSP Pipeline

    private var advancedDSPSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundColor(RadarTheme.beamCyan)
                        .font(.system(size: 10))
                    Text("ADVANCED DSP PIPELINE (TIER 1)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.gray)
                }
                Spacer()
                HStack(spacing: 6) {
                    Text(String(format: "%.0f Hz GRID", viewModel.radarSweepViewModel.resamplerRateHz))
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.phosphorGreen)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RadarTheme.phosphorGreen.opacity(0.15))
                        .cornerRadius(3)

                    Text(String(format: "JITTER: ±%.1f ms", viewModel.radarSweepViewModel.packetJitterMs))
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(viewModel.radarSweepViewModel.packetJitterMs < 5.0 ? RadarTheme.beamCyan : Color.orange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RadarTheme.bezel)
                        .cornerRadius(3)
                }
            }

            HStack(spacing: 12) {
                Toggle(isOn: $viewModel.isPhaseFusionEnabled) {
                    Text("Phase Fusion")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Color.white)
                }
                .toggleStyle(.checkbox)

                Toggle(isOn: $viewModel.isPCADenoisingEnabled) {
                    Text("PCA Denoise")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Color.white)
                }
                .toggleStyle(.checkbox)

                Toggle(isOn: $viewModel.isAdaptiveBaselineEnabled) {
                    Text("Adaptive Baseline")
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(Color.white)
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    // MARK: - 6. Calibration & Node Reboot

    private var actionButtonsSection: some View {
        VStack(spacing: 8) {
            // Calibration & Re-Zero Row
            HStack(spacing: 8) {
                Button {
                    viewModel.triggerCalibration()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scope")
                            .font(.system(size: 10))
                        Text("Calibrate")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(Color.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RadarTheme.phosphorGreen)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.radarSweepViewModel.isCalibrated && viewModel.calibrationProgress > 0 && viewModel.calibrationProgress < 1.0)

                Button {
                    viewModel.reZeroBaseline()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10))
                        Text("Re-Zero Baseline")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(RadarTheme.beamCyan)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(RadarTheme.beamCyan.opacity(0.18))
                    .cornerRadius(5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(RadarTheme.beamCyan.opacity(0.4), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(viewModel.isCalibrated ? "CALIBRATED" : (viewModel.calibrationProgress > 0 ? "CALIBRATING..." : "AWAITING"))
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(viewModel.isCalibrated ? RadarTheme.phosphorGreen : Color.orange)
                        Spacer()
                        Text(String(format: "%.0f%%", viewModel.calibrationProgress * 100))
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(RadarTheme.beamCyan)
                    }

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color.gray.opacity(0.25))
                                .frame(height: 5)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(RadarTheme.phosphorGreen)
                                .frame(width: geo.size.width * CGFloat(min(1.0, max(0.0, viewModel.calibrationProgress))), height: 5)
                        }
                    }
                    .frame(height: 5)
                }
            }

            // Reboot Row
            HStack {
                Spacer()
                Button {
                    viewModel.showRebootAlert = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.counterclockwise.circle.fill")
                            .font(.system(size: 11))
                        Text("Reboot Node")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(Color.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.15))
                    .cornerRadius(5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.red.opacity(0.4), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isCommandPending)
            }
        }
    }

    // MARK: - Validation Helper

    private func isValidIPv4(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let val = Int(part), val >= 0, val <= 255 else { return false }
        }
        return true
    }
}
