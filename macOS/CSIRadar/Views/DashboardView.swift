//
//  DashboardView.swift
//  CSIRadar
//
//  Master System Dashboard Layout: Radar PPI, Spectrum, Respiration, Variance, Controls & Telemetry
//  Conforms strictly to TASK-06 specifications.
//

import SwiftUI

public struct DashboardView: View {
    @ObservedObject public var viewModel: DashboardViewModel

    public init(viewModel: DashboardViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        ZStack {
            // Dark sci-fi application backdrop
            RadarTheme.background
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top Global Status & Navigation Bar (Pinned above scroll area)
                topStatusBar
                    .padding(.bottom, 6)

                // Strictly vertical scroll view for dashboard decks
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 12) {
                        // Upper Visualization Deck: 2 Columns
                        HStack(alignment: .top, spacing: 12) {
                            // Left Column: Radar Sweep PPI + Respiration Oscilloscope
                            VStack(spacing: 12) {
                                RadarSweepView(viewModel: viewModel.radarSweepViewModel)
                                    .frame(height: 300)

                                BreathingWaveformView(viewModel: viewModel.radarSweepViewModel)
                                    .frame(height: 270)
                            }
                            .frame(maxWidth: .infinity)

                            // Right Column: 64-OFDM Spectrum + 15s Variance History
                            VStack(spacing: 12) {
                                SubcarrierAmplitudeGraphView(viewModel: viewModel.radarSweepViewModel)
                                    .frame(height: 300)

                                VarianceHistoryGraphView(viewModel: viewModel.radarSweepViewModel)
                                    .frame(height: 270)
                            }
                            .frame(maxWidth: .infinity)
                        }

                        // Bottom Shelf Deck: Control Panel (Left) + Node Status Telemetry (Right)
                        HStack(alignment: .top, spacing: 12) {
                            ControlPanelView(viewModel: viewModel)
                                .frame(height: 310)
                                .frame(maxWidth: .infinity)

                            NodeStatusView(viewModel: viewModel)
                                .frame(height: 310)
                                .frame(maxWidth: .infinity)
                        }

                        // Collapsible Drawer Deck: Firmware Configuration & Live Log Console
                        if viewModel.isDrawerOpen {
                            FirmwareDrawerView(viewModel: viewModel)
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 40)
                }
            }
        }
        .frame(minWidth: 1000, minHeight: 500)
    }

    // MARK: - Top Status Bar

    private var topStatusBar: some View {
        HStack(spacing: 14) {
            // System Title & Pulse
            HStack(spacing: 8) {
                Circle()
                    .fill(viewModel.isConnected ? RadarTheme.phosphorGreen : (viewModel.isPaused ? Color.orange : Color.gray))
                    .frame(width: 10, height: 10)
                    .overlay(
                        Circle()
                            .stroke(viewModel.isConnected ? RadarTheme.phosphorGreen.opacity(0.5) : Color.clear, lineWidth: 2)
                            .scaleEffect(1.6)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("ESP32-C6 CSI RADAR & ROOM PRESENCE")
                        .font(.system(size: 13, weight: .black, design: .monospaced))
                        .foregroundColor(Color.white)
                    Text("PHASE 3 COMMAND CENTER • 64-OFDM SUBCARRIER HARNESS")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan.opacity(0.8))
                }
            }

            Spacer()

            // Ingestion Rate & Live Frame Rate
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(RadarTheme.beamCyan)
                    Text(String(format: "STREAM: %.1f Hz", viewModel.radarSweepViewModel.frameRateHz))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RadarTheme.bezel)
                .cornerRadius(4)

                // Active Transport Pill
                HStack(spacing: 5) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 10))
                        .foregroundColor(RadarTheme.phosphorGreen)
                    Text(viewModel.transportMode == .usb ? (viewModel.connectedPort != nil ? "USB (\(viewModel.connectedPort!.replacingOccurrences(of: "/dev/cu.", with: "")))" : "USB") : (viewModel.transportMode == .udp ? "UDP" : "BOTH"))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.phosphorGreen)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RadarTheme.bezel)
                .cornerRadius(4)

                // Quick Pause / Resume Button
                Button {
                    viewModel.togglePause()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10))
                        Text(viewModel.isPaused ? "RESUME" : "PAUSE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(viewModel.isPaused ? Color.black : Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(viewModel.isPaused ? Color.orange : RadarTheme.bezel)
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)

                // Firmware & Logs Drawer Toggle Button
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        viewModel.isDrawerOpen.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 10))
                        Text("FIRMWARE & LOGS")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(viewModel.isDrawerOpen ? Color.black : Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(viewModel.isDrawerOpen ? RadarTheme.beamCyan : RadarTheme.bezel)
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)

                // Connect / Disconnect Toggle Button
                Button {
                    if viewModel.isConnected {
                        viewModel.disconnect()
                    } else {
                        viewModel.connectSerial()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: viewModel.isConnected ? "xmark.circle.fill" : "bolt.circle.fill")
                            .font(.system(size: 10))
                        Text(viewModel.isConnected ? "DISCONNECT" : "CONNECT")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(viewModel.isConnected ? Color.red : Color.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(viewModel.isConnected ? Color.red.opacity(0.2) : RadarTheme.phosphorGreen)
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }
}
