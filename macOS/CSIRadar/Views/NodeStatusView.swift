//
//  NodeStatusView.swift
//  CSIRadar
//
//  Live Node Status & RF Telemetry Grid (6 Metric Cards)
//  Conforms strictly to TASK-06 specifications.
//

import SwiftUI

public struct NodeStatusView: View {
    @ObservedObject public var viewModel: DashboardViewModel

    public init(viewModel: DashboardViewModel) {
        self.viewModel = viewModel
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar

            LazyVGrid(columns: columns, spacing: 10) {
                // Card 1: Wi-Fi RSSI & RF Health
                rssiCard

                // Card 2: CSI Sampling Rate (Measured vs Target)
                samplingRateCard

                // Card 3: Packet Loss & Sequence Gaps
                packetLossCard

                // Card 4: Active Transport Channel
                activeTransportCard

                // Card 5: Destination Gateway IP & Mode
                gatewayIPCard

                // Card 6: Node Uptime & Available Heap
                uptimeAndHeapCard
            }
        }
        .padding(14)
        .background(RadarTheme.background)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(RadarTheme.gridHighlight.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(viewModel.isConnected ? RadarTheme.phosphorGreen : Color.orange)
                    .frame(width: 7, height: 7)
                Text("NODE TELEMETRY & RF HEALTH")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
            }

            Spacer()

            Text("ESP32-C6 NODE")
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundColor(RadarTheme.beamCyan)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RadarTheme.bezel)
                .cornerRadius(4)
        }
    }

    // MARK: - Card 1: RSSI Card

    private var rssiColor: Color {
        if viewModel.wifiRssi > -65 {
            return RadarTheme.phosphorGreen
        } else if viewModel.wifiRssi >= -80 {
            return Color.orange
        } else {
            return Color.red
        }
    }

    private var rssiHealthText: String {
        if viewModel.wifiRssi > -65 {
            return "EXCELLENT"
        } else if viewModel.wifiRssi >= -80 {
            return "GOOD"
        } else {
            return "POOR"
        }
    }

    private var rssiCard: some View {
        metricCard(
            title: "AP WI-FI RSSI",
            icon: "wifi"
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(viewModel.wifiRssi)")
                    .font(.system(size: 20, weight: .black, design: .monospaced))
                    .foregroundColor(rssiColor)
                Text("dBm")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
                Text(rssiHealthText)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(rssiColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(rssiColor.opacity(0.18))
                    .cornerRadius(3)
            }
        }
    }

    // MARK: - Card 2: Sampling Rate Card

    private var isRateSynced: Bool {
        let target = Double(viewModel.selectedRate)
        guard target > 0 else { return true }
        let diff = abs(Double(viewModel.actualHz) - target)
        return (diff / target) <= 0.05
    }

    private var samplingRateCard: some View {
        metricCard(
            title: "CSI SAMPLING RATE",
            icon: "speedometer"
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(viewModel.actualHz)")
                    .font(.system(size: 20, weight: .black, design: .monospaced))
                    .foregroundColor(isRateSynced ? RadarTheme.phosphorGreen : Color.red)
                Text("/ \(viewModel.selectedRate) Hz")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
                Text(isRateSynced ? "LOCKED" : "DESYNC")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(isRateSynced ? RadarTheme.phosphorGreen : Color.red)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background((isRateSynced ? RadarTheme.phosphorGreen : Color.red).opacity(0.18))
                    .cornerRadius(3)
            }
        }
    }

    // MARK: - Card 3: Packet Loss & Drops Card

    private var packetLossCard: some View {
        let loss = viewModel.packetLossPercentage
        let lossColor: Color = (loss < 1.0) ? RadarTheme.phosphorGreen : ((loss < 5.0) ? Color.orange : Color.red)

        return metricCard(
            title: "PACKET LOSS & DROPS",
            icon: "waveform.badge.exclamationmark"
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text(String(format: "%.2f%%", loss))
                    .font(.system(size: 20, weight: .black, design: .monospaced))
                    .foregroundColor(lossColor)
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(viewModel.droppedFrames) node drop")
                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                        .foregroundColor(viewModel.droppedFrames > 0 ? Color.orange : Color.gray)
                    Text("\(viewModel.droppedSequenceGaps) seq gap")
                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                        .foregroundColor(viewModel.droppedSequenceGaps > 0 ? Color.red : Color.gray)
                }
            }
        }
    }

    // MARK: - Card 4: Active Transport Badge

    private var activeTransportCard: some View {
        let mode = viewModel.transportMode
        let modeColor: Color
        let modeText: String

        switch mode {
        case .usb:
            modeColor = RadarTheme.beamCyan
            modeText = "USB SERIAL"
        case .udp:
            modeColor = RadarTheme.phosphorGreen
            modeText = "WI-FI UDP"
        case .both:
            modeColor = Color(red: 255 / 255, green: 179 / 255, blue: 0 / 255)
            modeText = "BOTH CONCURRENT"
        }

        return metricCard(
            title: "ACTIVE TRANSPORT",
            icon: "cable.connector"
        ) {
            HStack(alignment: .center) {
                Text(modeText)
                    .font(.system(size: 14, weight: .black, design: .monospaced))
                    .foregroundColor(modeColor)
                Spacer()
                Circle()
                    .fill(modeColor)
                    .frame(width: 8, height: 8)
            }
        }
    }

    // MARK: - Card 5: Gateway IP Card

    private var gatewayIPCard: some View {
        metricCard(
            title: "PROBE DESTINATION",
            icon: "network"
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text(viewModel.activeGatewayIP)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white)
                    .lineLimit(1)
                Spacer()
                if viewModel.targetMode == .autoGateway {
                    Text("[AUTO]")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.phosphorGreen)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RadarTheme.phosphorGreen.opacity(0.18))
                        .cornerRadius(3)
                } else {
                    Text("[MANUAL]")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18))
                        .cornerRadius(3)
                }
            }
        }
    }

    // MARK: - Card 6: Uptime & Heap Card

    private var uptimeAndHeapCard: some View {
        metricCard(
            title: "NODE UPTIME & MEMORY",
            icon: "memorychip"
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text(viewModel.formattedUptime)
                    .font(.system(size: 15, weight: .black, design: .monospaced))
                    .foregroundColor(Color.white)
                Spacer()
                HStack(spacing: 4) {
                    Text(viewModel.formattedHeapFree)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(RadarTheme.beamCyan)
                    Text("FREE")
                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                        .foregroundColor(Color.gray)
                }
            }
        }
    }

    // MARK: - Common Metric Card Container

    private func metricCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9))
                    .foregroundColor(RadarTheme.beamCyan)
                Text(title)
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.gray)
                Spacer()
            }

            content()
        }
        .padding(10)
        .background(RadarTheme.bezel.opacity(0.6))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(RadarTheme.gridHighlight.opacity(0.2), lineWidth: 1)
        )
    }
}
